//
//  AppStoreConnectService.swift
//  Cue
//
//  App Store Connect API client with ES256 JWT authentication.
//  Ports the auth + common read paths from App-Store-Connect-CLI
//  (https://github.com/rorkai/App-Store-Connect-CLI) into Swift so Cue can
//  surface release metadata (apps, builds, TestFlight groups, versions) in-app.
//

import Foundation
import Combine
import CryptoKit
import Security

final class AppStoreConnectService: ObservableObject {
    static let shared = AppStoreConnectService()

    // MARK: - Credentials

    /// Immutable credential bundle. The `.p8` key is stored in PEM form exactly
    /// as Apple emits it; we parse the inner base64 into a P-256 private key on
    /// every JWT refresh.
    struct Credentials: Equatable {
        var name: String
        var keyID: String
        var issuerID: String
        var privateKeyPEM: String
    }

    @Published private(set) var credentials: Credentials?
    @Published private(set) var isAuthenticated: Bool = false
    @Published private(set) var lastError: String?

    // JWT lifetime. Apple allows up to 20 minutes; we refresh at 15.
    private var cachedJWT: String?
    private var cachedJWTExpiry: Date?

    // MARK: - Persistence keys

    private let keychainService = "com.cue.appstoreconnect"
    private let nameKey = "asc_name"
    private let keyIDKey = "asc_key_id"
    private let issuerIDKey = "asc_issuer_id"
    private let privateKeyKey = "asc_private_key_pem"

    // MARK: - Init

    private init() {
        loadCredentials()
    }

    // MARK: - Public auth API

    /// Store credentials after the user enters them on `AppStoreConnectAuthView`.
    /// Returns true if the stored key parses and signs a probe JWT successfully.
    @discardableResult
    func saveCredentials(name: String, keyID: String, issuerID: String, privateKeyPEM: String) -> Bool {
        let creds = Credentials(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            keyID: keyID.trimmingCharacters(in: .whitespacesAndNewlines),
            issuerID: issuerID.trimmingCharacters(in: .whitespacesAndNewlines),
            privateKeyPEM: privateKeyPEM
        )

        do {
            _ = try signJWT(for: creds)
        } catch {
            lastError = "Invalid .p8 key: \(error.localizedDescription)"
            print("❌ ASC: Credential validation failed - \(error)")
            return false
        }

        saveToKeychain(key: nameKey, value: creds.name)
        saveToKeychain(key: keyIDKey, value: creds.keyID)
        saveToKeychain(key: issuerIDKey, value: creds.issuerID)
        saveToKeychain(key: privateKeyKey, value: creds.privateKeyPEM)

        credentials = creds
        isAuthenticated = true
        lastError = nil
        // Force fresh JWT next request
        cachedJWT = nil
        cachedJWTExpiry = nil
        print("✅ ASC: Credentials saved for \(creds.name) (kid=\(creds.keyID))")
        return true
    }

    /// Clear all stored credentials. Mirrors `asc auth logout`.
    func signOut() {
        deleteFromKeychain(key: nameKey)
        deleteFromKeychain(key: keyIDKey)
        deleteFromKeychain(key: issuerIDKey)
        deleteFromKeychain(key: privateKeyKey)
        credentials = nil
        isAuthenticated = false
        cachedJWT = nil
        cachedJWTExpiry = nil
        lastError = nil
        print("👋 ASC: Signed out")
    }

    // MARK: - Read endpoints (wraps `asc apps list`, `asc builds list`, …)

    func listApps(limit: Int = 50) async throws -> [ASCApp] {
        try await getList(path: "/v1/apps", query: ["limit": String(limit), "sort": "name"])
    }

    func listBuilds(appID: String, limit: Int = 25) async throws -> [ASCBuild] {
        try await getList(
            path: "/v1/builds",
            query: [
                "filter[app]": appID,
                "limit": String(limit),
                "sort": "-uploadedDate"
            ]
        )
    }

    func listBetaGroups(appID: String, limit: Int = 50) async throws -> [ASCBetaGroup] {
        try await getList(
            path: "/v1/betaGroups",
            query: [
                "filter[app]": appID,
                "limit": String(limit),
                "sort": "name"
            ]
        )
    }

    func listBetaTesters(betaGroupID: String, limit: Int = 100) async throws -> [ASCBetaTester] {
        try await getList(
            path: "/v1/betaGroups/\(betaGroupID)/betaTesters",
            query: ["limit": String(limit)]
        )
    }

    func listAppStoreVersions(appID: String, limit: Int = 25) async throws -> [ASCAppStoreVersion] {
        try await getList(
            path: "/v1/apps/\(appID)/appStoreVersions",
            query: ["limit": String(limit)]
        )
    }

    // MARK: - Core HTTP

    private let baseURL = URL(string: "https://api.appstoreconnect.apple.com")!

    private func getList<T: Decodable>(path: String, query: [String: String]) async throws -> [T] {
        guard var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw ServiceError.badURL
        }
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw ServiceError.badURL }

        let jwt = try currentJWT()
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: req)
        try Self.throwIfError(data: data, response: response)

        let decoder = JSONDecoder()
        let envelope = try decoder.decode(ArrayEnvelope<T>.self, from: data)
        return envelope.data
    }

    private struct ArrayEnvelope<T: Decodable>: Decodable {
        let data: [T]
    }

    private static func throwIfError(data: Data, response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw ServiceError.invalidResponse
        }
        guard !(200..<300).contains(http.statusCode) else { return }

        if let apiError = try? JSONDecoder().decode(ASCErrorResponse.self, from: data),
           let first = apiError.errors.first {
            throw ServiceError.apiError(status: http.statusCode, title: first.title, detail: first.detail)
        }
        throw ServiceError.httpStatus(http.statusCode)
    }

    // MARK: - JWT generation

    /// Returns a valid JWT, regenerating if within 60 s of expiry.
    private func currentJWT() throws -> String {
        guard let creds = credentials else { throw ServiceError.notAuthenticated }

        if let jwt = cachedJWT, let exp = cachedJWTExpiry, Date() < exp.addingTimeInterval(-60) {
            return jwt
        }

        let jwt = try signJWT(for: creds)
        cachedJWT = jwt
        // ASC tokens expire at `exp` claim (15 min from now below).
        cachedJWTExpiry = Date().addingTimeInterval(15 * 60)
        return jwt
    }

    private func signJWT(for creds: Credentials) throws -> String {
        let header: [String: Any] = [
            "alg": "ES256",
            "kid": creds.keyID,
            "typ": "JWT"
        ]
        let now = Int(Date().timeIntervalSince1970)
        let payload: [String: Any] = [
            "iss": creds.issuerID,
            "iat": now,
            "exp": now + 15 * 60,
            "aud": "appstoreconnect-v1"
        ]

        let headerData = try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys])
        let payloadData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])

        let headerB64 = Self.base64URLEncode(headerData)
        let payloadB64 = Self.base64URLEncode(payloadData)
        let signingInput = "\(headerB64).\(payloadB64)"

        let key = try Self.parseP8(pem: creds.privateKeyPEM)
        guard let inputData = signingInput.data(using: .utf8) else {
            throw ServiceError.signingFailed
        }
        let signature = try key.signature(for: inputData)
        let sigB64 = Self.base64URLEncode(signature.rawRepresentation)

        return "\(signingInput).\(sigB64)"
    }

    /// Parse a `.p8` PEM EC private key into CryptoKit's P256 signing key.
    /// Apple emits PKCS#8, which CryptoKit accepts directly via `pemRepresentation`.
    private static func parseP8(pem: String) throws -> P256.Signing.PrivateKey {
        let trimmed = pem.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("-----BEGIN") {
            return try P256.Signing.PrivateKey(pemRepresentation: trimmed)
        }
        // Bare base64 body — reconstruct a PKCS#8 PEM wrapper.
        let rebuilt = """
        -----BEGIN PRIVATE KEY-----
        \(trimmed)
        -----END PRIVATE KEY-----
        """
        return try P256.Signing.PrivateKey(pemRepresentation: rebuilt)
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Errors

    enum ServiceError: LocalizedError {
        case notAuthenticated
        case badURL
        case invalidResponse
        case signingFailed
        case httpStatus(Int)
        case apiError(status: Int, title: String, detail: String?)

        var errorDescription: String? {
            switch self {
            case .notAuthenticated: return "Not signed in to App Store Connect."
            case .badURL: return "Invalid request URL."
            case .invalidResponse: return "Invalid HTTP response."
            case .signingFailed: return "Failed to sign JWT."
            case .httpStatus(let code): return "App Store Connect returned HTTP \(code)."
            case .apiError(let status, let title, let detail):
                if let detail { return "ASC \(status): \(title) — \(detail)" }
                return "ASC \(status): \(title)"
            }
        }
    }

    // MARK: - Keychain

    private func loadCredentials() {
        guard
            let name = loadFromKeychain(key: nameKey),
            let keyID = loadFromKeychain(key: keyIDKey),
            let issuerID = loadFromKeychain(key: issuerIDKey),
            let pem = loadFromKeychain(key: privateKeyKey)
        else {
            print("ℹ️ ASC: No stored credentials")
            return
        }
        credentials = Credentials(name: name, keyID: keyID, issuerID: issuerID, privateKeyPEM: pem)
        isAuthenticated = true
        print("✅ ASC: Loaded stored credentials (\(name))")
    }

    private func saveToKeychain(key: String, value: String) {
        deleteFromKeychain(key: key)
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            print("❌ ASC Keychain: failed to save \(key), status \(status)")
        }
    }

    private func loadFromKeychain(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    private func deleteFromKeychain(key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }
}
