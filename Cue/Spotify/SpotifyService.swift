import AuthenticationServices
import Combine
import CryptoKit
import Foundation
import OSLog
import Security
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A public OAuth client: no client secret is shipped or needed. Credentials stay in Keychain.
@MainActor
final class SpotifyService: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = SpotifyService()
    static let redirectURI = "cue-spotify://callback"
    @Published private(set) var isConnected = false
    @Published private(set) var isBusy = false
    @Published private(set) var isAuthenticating = false
    @Published private(set) var accountName = "Spotify"
    @Published private(set) var playlists: [SpotifyPlaylist] = []
    @Published private(set) var tracks: [SpotifyTrack] = []
    @Published private(set) var nextPage: URL?
    @Published var errorMessage: String?
    @Published private(set) var connectionRevision = UUID()
    var permitsInAppPlayback: Bool { credentials?.permitsInAppPlayback == true }
    var configuredClientID: String {
        get { UserDefaults.standard.string(forKey: "spotify.clientID") ?? (Bundle.main.object(forInfoDictionaryKey: "CueSpotifyClientID") as? String ?? "") }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "spotify.clientID") }
    }
    private var credentials: SpotifyCredentials?
    private var authSession: ASWebAuthenticationSession?
    private var refreshTask: Task<SpotifyCredentials, Error>?
    private var generation = UUID()
    private let logger = Logger(subsystem: "Cue", category: "Spotify")
    private let keychainService = (Bundle.main.bundleIdentifier ?? "Cue") + ".spotify"

    override init() {
        super.init()
        if let data = readCredentials(), let saved = try? JSONDecoder().decode(SpotifyCredentials.self, from: data) {
            credentials = saved
            isConnected = true
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(macOS)
        return NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
        #else
        return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        #endif
    }

    func connect(clientID rawID: String) {
        guard !isBusy else { return }
        let clientID = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clientID.count == 32, clientID.allSatisfy({ $0.isHexDigit }) else {
            errorMessage = "Spotify connection is unavailable in this build. Please update Cue and try again."; return
        }
        configuredClientID = clientID
        errorMessage = nil
        isBusy = true
        isAuthenticating = true
        refreshTask?.cancel(); refreshTask = nil
        generation = UUID()
        let attempt = generation
        let verifier = randomString()
        let state = randomString()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            .init(name: "client_id", value: clientID), .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: Self.redirectURI), .init(name: "state", value: state),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "code_challenge", value: challenge),
            .init(name: "scope", value: "playlist-read-private playlist-read-collaborative user-library-read user-read-playback-state user-modify-playback-state streaming user-read-email user-read-private")
        ]
        authSession = ASWebAuthenticationSession(url: components.url!, callbackURLScheme: "cue-spotify") { [weak self] callback, error in
            Task { @MainActor in
                guard let self, self.generation == attempt else { return }
                defer { if self.generation == attempt { self.isBusy = false; self.isAuthenticating = false; self.authSession = nil } }
                guard let callback else {
                    if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                        self.errorMessage = "Spotify sign-in couldn't finish. Try again."
                    }
                    return
                }
                do {
                    let code = try Self.authorizationCode(callback: callback, expectedState: state)
                    let token = try await self.exchange(["grant_type": "authorization_code", "code": code,
                        "redirect_uri": Self.redirectURI, "client_id": clientID, "code_verifier": verifier])
                    guard self.generation == attempt else { return }
                    guard let refresh = token.refresh_token else { throw SpotifyFailure.message("Spotify sign-in did not finish. Please reconnect.") }
                    let saved = SpotifyCredentials(clientID: clientID, accessToken: token.access_token, refreshToken: refresh,
                        expiresAt: Date().addingTimeInterval(token.expires_in), scopes: token.scope)
                    try self.saveCredentials(saved)
                    self.credentials = saved
                    self.isConnected = true
                    self.connectionRevision = UUID()
                    self.logger.info("Spotify connected")
                } catch { if self.generation == attempt { self.errorMessage = error.localizedDescription } }
            }
        }
        authSession?.presentationContextProvider = self
        if authSession?.start() != true { isBusy = false; isAuthenticating = false; authSession = nil; errorMessage = "Couldn't open Spotify sign-in." }
    }

    func cancelSignIn() {
        guard isAuthenticating else { return }
        generation = UUID()
        authSession?.cancel(); authSession = nil
        isBusy = false; isAuthenticating = false
    }

    static func authorizationCode(callback: URL, expectedState: String) throws -> String {
        guard callback.scheme == "cue-spotify", callback.host == "callback",
              callback.path.isEmpty || callback.path == "/" else { throw SpotifyFailure.message("Spotify sign-in couldn't be completed. Please try again.") }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == expectedState else {
            throw SpotifyFailure.message("Spotify sign-in couldn't be verified. Try again.")
        }
        if items.contains(where: { $0.name == "error" }) { throw SpotifyFailure.message("Spotify access was declined.") }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw SpotifyFailure.message("Spotify did not return a sign-in code.")
        }
        return code
    }

    func disconnect() {
        generation = UUID()
        authSession?.cancel(); authSession = nil
        refreshTask?.cancel(); refreshTask = nil
        credentials = nil; isConnected = false; isBusy = false; isAuthenticating = false
        playlists = []; tracks = []; nextPage = nil
        errorMessage = nil; accountName = "Spotify"
        connectionRevision = UUID()
        SecItemDelete(keychainQuery() as CFDictionary)
    }

    func loadLibrary() async {
        await perform {
            self.nextPage = nil
            let profile: SpotifyProfile = try await self.get("me")
            let page: SpotifyPage<SpotifyPlaylist> = try await self.get("me/playlists?limit=50")
            self.accountName = profile.display_name ?? "Spotify"
            self.playlists = page.items
            self.nextPage = page.next
            self.tracks = []
        }
    }

    func clearSearch() { tracks = []; nextPage = nil }

    func loadTracks(playlist: SpotifyPlaylist? = nil, search: String? = nil) async {
        await perform {
            self.tracks = []; self.nextPage = nil
            if let search, !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var query = URLComponents()
                query.queryItems = [.init(name: "q", value: search), .init(name: "type", value: "track"), .init(name: "limit", value: "10")]
                let result: SpotifySearch = try await self.get("search?" + (query.percentEncodedQuery ?? ""))
                self.tracks = result.tracks?.items ?? []; self.nextPage = result.tracks?.next
            } else if let playlist {
                let page: SpotifyPage<SpotifyPlaylistEntry> = try await self.get("playlists/\(playlist.id)/items?limit=50")
                self.tracks = page.items.compactMap(\.item); self.nextPage = page.next
            } else {
                let page: SpotifyPage<SpotifySavedTrack> = try await self.get("me/tracks?limit=50")
                self.tracks = page.items.map(\.track); self.nextPage = page.next
            }
        }
    }

    func loadMore(showingPlaylists: Bool, liked: Bool, searching: Bool) async {
        guard let url = nextPage else { return }
        await perform {
            if showingPlaylists {
                let page: SpotifyPage<SpotifyPlaylist> = try await self.get(url)
                self.playlists += page.items; self.nextPage = page.next
            } else if searching {
                let page: SpotifyPage<SpotifyTrack> = try await self.get(url)
                self.tracks += page.items; self.nextPage = page.next
            } else if liked {
                let page: SpotifyPage<SpotifySavedTrack> = try await self.get(url)
                self.tracks += page.items.map(\.track); self.nextPage = page.next
            } else {
                let page: SpotifyPage<SpotifyPlaylistEntry> = try await self.get(url)
                self.tracks += page.items.compactMap(\.item); self.nextPage = page.next
            }
        }
    }

    /// Tokens go only to the official SDK in Cue's isolated, trusted player document.
    func inAppPlaybackToken() async throws -> String {
        guard permitsInAppPlayback else { throw SpotifyFailure.message("Reconnect Spotify to enable playback in Cue.") }
        return try await accessToken()
    }

    func playInCue(deviceID: String, uris: [String]? = nil, context: String? = nil,
                   beforePlayback: () -> Void) async {
        guard !deviceID.isEmpty else { errorMessage = "Cue's Spotify player is not ready yet."; return }
        await perform {
            var url = URLComponents(string: "https://api.spotify.com/v1/me/player/play")!
            url.queryItems = [.init(name: "device_id", value: deviceID)]
            var body: [String: Any] = [:]
            if let context { body["context_uri"] = context }
            else if let uris, !uris.isEmpty { body["uris"] = uris }
            _ = try await self.request(url.url!, method: "PUT", body: body.isEmpty ? nil : body)
            beforePlayback()
        }
    }

    func queueInCue(_ uri: String, deviceID: String) async {
        guard !deviceID.isEmpty else { errorMessage = "Cue's Spotify player is not ready yet."; return }
        await perform {
            var url = URLComponents(string: "https://api.spotify.com/v1/me/player/queue")!
            url.queryItems = [.init(name: "device_id", value: deviceID), .init(name: "uri", value: uri)]
            _ = try await self.request(url.url!, method: "POST")
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        guard !isBusy, isConnected else { return }
        isBusy = true; errorMessage = nil
        let attempt = generation
        defer { if generation == attempt { isBusy = false } }
        do { try await action() }
        catch is CancellationError {} catch { if generation == attempt { errorMessage = error.localizedDescription } }
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try await get(URL(string: "https://api.spotify.com/v1/" + path)!)
    }
    private func get<T: Decodable>(_ url: URL) async throws -> T {
        try JSONDecoder().decode(T.self, from: await request(url))
    }
    private func request(_ url: URL, method: String = "GET", body: [String: Any]? = nil, retry: Bool = true) async throws -> Data {
        guard url.scheme == "https", url.host == "api.spotify.com", url.path.hasPrefix("/v1/") else {
            throw SpotifyFailure.message("Unexpected Spotify API address.")
        }
        let attempt = generation
        let token = try await accessToken()
        var request = URLRequest(url: url); request.httpMethod = method; request.timeoutInterval = 25
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body); request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await URLSession.shared.data(for: request)
        try Task.checkCancellation()
        guard generation == attempt else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw SpotifyFailure.message("Spotify didn't respond.") }
        if http.statusCode == 401 && retry {
            _ = try await accessToken(forceRefresh: true)
            return try await self.request(url, method: method, body: body, retry: false)
        }
        guard (200..<300).contains(http.statusCode) else {
            switch http.statusCode {
            case 401: throw SpotifyFailure.message("Spotify sign-in expired. Disconnect and reconnect.")
            case 403:
                if url.path.hasPrefix("/v1/playlists/") && url.path.hasSuffix("/items") {
                    throw SpotifyFailure.message("Spotify doesn't let Cue browse this playlist. Open it in Spotify to see its tracks.")
                }
                if url.path.hasPrefix("/v1/me/player") {
                    throw SpotifyFailure.message("Spotify couldn't control playback. Check that you're signed in with Premium and your device is ready.")
                }
                throw SpotifyFailure.message("Spotify denied access to your library. Please disconnect and reconnect.")
            case 404: throw SpotifyFailure.message("Cue's Spotify player is not ready. Try reconnecting its audio player, then select a song again.")
            case 429: throw SpotifyFailure.message("Spotify is limiting requests. Try again after \(http.value(forHTTPHeaderField: "Retry-After") ?? "a few") seconds.")
            default: throw SpotifyFailure.message("Spotify request failed (\(http.statusCode)). Try again.")
            }
        }
        return data
    }

    private func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let saved = credentials else { throw SpotifyFailure.message("Connect Spotify first.") }
        if !forceRefresh && saved.expiresAt.timeIntervalSinceNow > 60 { return saved.accessToken }
        let attempt = generation
        if refreshTask == nil {
            refreshTask = Task {
                let token = try await self.exchange(["grant_type": "refresh_token", "refresh_token": saved.refreshToken, "client_id": saved.clientID])
                return SpotifyCredentials(clientID: saved.clientID, accessToken: token.access_token,
                    refreshToken: token.refresh_token ?? saved.refreshToken, expiresAt: Date().addingTimeInterval(token.expires_in),
                    scopes: token.scope ?? saved.scopes)
            }
        }
        guard let task = refreshTask else { throw CancellationError() }
        defer { if generation == attempt { refreshTask = nil } }
        let updated = try await task.value
        guard generation == attempt else { throw CancellationError() }
        try saveCredentials(updated); credentials = updated
        return updated.accessToken
    }

    private func exchange(_ fields: [String: String]) async throws -> SpotifyTokenResponse {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"; request.timeoutInterval = 25
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = fields.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) }
        request.httpBody = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw SpotifyFailure.message("Spotify sign-in couldn't finish. Please try again.") }
        return try JSONDecoder().decode(SpotifyTokenResponse.self, from: data)
    }
    private func randomString() -> String { (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "") }
    private func keychainQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: "spotify"]
    }
    private func readCredentials() -> Data? {
        var query = keychainQuery(); query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }
    private func saveCredentials(_ saved: SpotifyCredentials) throws {
        let data = try JSONEncoder().encode(saved)
        let query = keychainQuery()
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var added = query; added[kSecValueData as String] = data
            added[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(added as CFDictionary, nil) == errSecSuccess else { throw SpotifyFailure.message("Couldn't save Spotify sign-in. Please try again.") }
        } else if status != errSecSuccess { throw SpotifyFailure.message("Couldn't save Spotify sign-in. Please try again.") }
    }
}
