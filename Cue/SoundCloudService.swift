//
//  SoundCloudService.swift
//  Cue
//
//  SoundCloud API integration and OAuth
//

import Foundation
import Combine
import UIKit
import Security
import CryptoKit

/// Result of token validation - distinguishes auth failures from network issues
enum TokenValidationResult {
    case valid           // Token is valid (200 response)
    case invalid         // Token is expired/revoked (401 response)
    case networkError    // Network issue - token might still be valid
}

class SoundCloudService: ObservableObject {
    static let shared = SoundCloudService()

    private let clientID = "eghdP7g2b4pUId22Cv1St5Z51WVpEe5C"
    private let clientSecret = "q2uKoP01teOpxTNqHtwgGtdogDqJMa9H"
    private let redirectURI = "cue://soundcloud/callback"
    private let googleAPIKey = "AIzaSyDE9W-NPnOdlnRq4ZzFTOwOmzrBs1WL-fQ"
    private let googleSearchEngineID = "c1e1166bf148d4301"

    @Published var isAuthenticated = false
    @Published var accessToken: String?
    @Published var refreshToken: String?
    @Published var tokenExpiry: Date?

    private let tokenKey = "soundcloud_access_token"
    private let refreshTokenKey = "soundcloud_refresh_token"
    private let tokenExpiryKey = "soundcloud_token_expiry"
    private let keychainService = "com.cue.soundcloud"

    // PKCE state stored between authorization and token exchange
    private var codeVerifier: String?

    /// Check if token needs refresh (5 minutes before expiry)
    var tokenNeedsRefresh: Bool {
        guard let expiry = tokenExpiry else { return accessToken != nil } // If no expiry recorded but have token, assume needs refresh
        return Date() > expiry.addingTimeInterval(-300) // 5 min buffer before expiry
    }

    private init() {
        loadAllTokens()

        // Observe iCloud changes to sync token across devices
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(iCloudStoreDidChange),
            name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default
        )

        // Trigger iCloud sync on startup
        NSUbiquitousKeyValueStore.default.synchronize()

        print("☁️ SoundCloud: iCloud sync observer registered")
    }

    @objc private func iCloudStoreDidChange(_ notification: Notification) {
        print("☁️ SoundCloud: iCloud store changed externally")

        // Get the changed keys
        if let changedKeys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String],
           changedKeys.contains(tokenKey) {

            print("☁️ SoundCloud: Token changed in iCloud, syncing locally...")

            // Load the updated token from iCloud
            if let iCloudToken = NSUbiquitousKeyValueStore.default.string(forKey: tokenKey), !iCloudToken.isEmpty {
                print("☁️ SoundCloud: Syncing token from iCloud (length: \(iCloudToken.count))")

                // Update local state
                DispatchQueue.main.async {
                    self.accessToken = iCloudToken
                    self.isAuthenticated = true

                    // Save to Keychain for persistence across builds
                    self.saveToKeychain(key: self.tokenKey, value: iCloudToken)

                    print("✅ SoundCloud: Token synced from iCloud successfully")
                }
            } else {
                // Token was removed in iCloud - BUT don't clear if we have a valid local token
                // This prevents accidental logout from iCloud sync issues
                print("☁️ SoundCloud: Token was removed in iCloud")

                // Check if we have a valid local token before clearing
                if let localToken = self.loadFromKeychain(key: self.tokenKey), !localToken.isEmpty {
                    print("⚠️ SoundCloud: Keeping local Keychain token despite iCloud being empty (protecting against sync issues)")
                    // Re-sync our local token back to iCloud
                    NSUbiquitousKeyValueStore.default.set(localToken, forKey: self.tokenKey)
                    NSUbiquitousKeyValueStore.default.synchronize()
                    print("☁️ SoundCloud: Re-synced local token back to iCloud")
                } else {
                    // No local token either, so we're truly logged out
                    print("☁️ SoundCloud: No local token found, clearing authentication state")
                    DispatchQueue.main.async {
                        self.accessToken = nil
                        self.isAuthenticated = false
                    }
                }
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Keychain Operations (persists across app reinstalls)

    private func deleteFromKeychain(key: String? = nil) {
        let accountKey = key ?? tokenKey
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: accountKey
        ]

        let status = SecItemDelete(query as CFDictionary)

        if status == errSecSuccess || status == errSecItemNotFound {
            print("✅ Keychain: Deleted \(accountKey)")
        } else {
            print("⚠️ Keychain: Delete status for \(accountKey): \(status)")
        }
    }

    private func saveToKeychain(key: String, value: String) {
        // Delete any existing value first
        deleteFromKeychain(key: key)

        guard let data = value.data(using: .utf8) else {
            print("❌ Keychain: Failed to convert \(key) to data")
            return
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        let status = SecItemAdd(query as CFDictionary, nil)

        if status == errSecSuccess {
            print("✅ Keychain: Saved \(key)")
        } else {
            print("❌ Keychain: Failed to save \(key), status: \(status)")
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

        if status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) {
            return value
        } else if status == errSecItemNotFound {
            print("⚠️ Keychain: No value found for \(key)")
        } else {
            print("❌ Keychain: Failed to load \(key), status: \(status)")
        }

        return nil
    }

    // MARK: - Token Persistence

    /// Save all tokens (access, refresh, expiry) to Keychain and iCloud
    private func saveAllTokens(accessToken: String, refreshToken: String?, expiry: Date?) {
        print("💾 SoundCloud: Saving all tokens...")

        // Save access token to Keychain
        saveToKeychain(key: tokenKey, value: accessToken)

        // Save refresh token to Keychain
        if let refresh = refreshToken {
            saveToKeychain(key: refreshTokenKey, value: refresh)
            print("💾 SoundCloud: Refresh token saved to Keychain")
        }

        // Save token expiry to UserDefaults (not sensitive)
        if let exp = expiry {
            UserDefaults.standard.set(exp, forKey: tokenExpiryKey)
            print("💾 SoundCloud: Token expiry saved: \(exp)")
        }

        // Save access token to iCloud for cross-device sync
        NSUbiquitousKeyValueStore.default.set(accessToken, forKey: tokenKey)
        NSUbiquitousKeyValueStore.default.synchronize()

        print("✅ SoundCloud: All tokens saved successfully")
    }

    /// Load all tokens from storage on startup
    private func loadAllTokens() {
        print("🔍 SoundCloud: Loading all tokens from storage...")

        // Try to load access token from Keychain first
        if let keychainToken = loadFromKeychain(key: tokenKey), !keychainToken.isEmpty {
            print("🔐 SoundCloud: Found access token in Keychain")
            accessToken = keychainToken
            isAuthenticated = true
        } else if let iCloudToken = NSUbiquitousKeyValueStore.default.string(forKey: tokenKey), !iCloudToken.isEmpty {
            // Try iCloud as fallback
            print("☁️ SoundCloud: Found access token in iCloud")
            accessToken = iCloudToken
            isAuthenticated = true
            // Save to Keychain for faster local access
            saveToKeychain(key: tokenKey, value: iCloudToken)
        }

        // Load refresh token from Keychain
        if let refresh = loadFromKeychain(key: refreshTokenKey), !refresh.isEmpty {
            refreshToken = refresh
            print("🔐 SoundCloud: Found refresh token in Keychain")
        }

        // Load token expiry from UserDefaults
        if let expiry = UserDefaults.standard.object(forKey: tokenExpiryKey) as? Date {
            tokenExpiry = expiry
            print("🔐 SoundCloud: Token expiry loaded: \(expiry)")

            // Check if token is already expired
            if Date() > expiry {
                print("⚠️ SoundCloud: Access token appears expired, will need refresh")
            }
        }

        if isAuthenticated {
            print("✅ SoundCloud: Authentication restored from storage")
        } else {
            print("⚠️ SoundCloud: No saved tokens found")
        }
    }

    // MARK: - PKCE (Proof Key for Code Exchange)

    /// Generate cryptographically random code verifier for PKCE
    private func generateCodeVerifier() -> String {
        var buffer = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, buffer.count, &buffer)
        return Data(buffer).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Generate code challenge from verifier using SHA-256
    private func generateCodeChallenge(from verifier: String) -> String {
        let data = Data(verifier.utf8)
        let hash = SHA256.hash(data: data)
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Authentication

    func getAuthorizationURL() -> URL? {
        // Generate and store PKCE verifier
        let verifier = generateCodeVerifier()
        self.codeVerifier = verifier
        let challenge = generateCodeChallenge(from: verifier)

        // Generate state for CSRF protection
        let state = UUID().uuidString

        print("🔐 SoundCloud: Generated PKCE verifier (length: \(verifier.count)) and challenge")

        var components = URLComponents(string: "https://soundcloud.com/connect")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state)
        ]
        return components?.url
    }
    
    func handleCallback(url: URL) async -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value else {
            return false
        }
        
        return await exchangeCodeForToken(code: code)
    }
    
    private func exchangeCodeForToken(code: String) async -> Bool {
        print("🔐 SoundCloud: Starting token exchange with code: \(String(code.prefix(10)))...")

        // Verify we have the PKCE code verifier from authorization
        guard let verifier = codeVerifier else {
            print("❌ SoundCloud: No PKCE code verifier available - authorization may have been interrupted")
            return false
        }

        // CORRECT endpoint per SoundCloud OAuth 2.1 docs
        guard let url = URL(string: "https://secure.soundcloud.com/oauth/token") else {
            print("❌ SoundCloud: Invalid token exchange URL")
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30

        // Include PKCE code_verifier per OAuth 2.1 spec
        let parameters = [
            "grant_type": "authorization_code",
            "client_id": clientID,
            "client_secret": clientSecret,
            "redirect_uri": redirectURI,
            "code": code,
            "code_verifier": verifier
        ]

        let bodyString = parameters.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        request.httpBody = bodyString.data(using: .utf8)

        print("🔐 SoundCloud: Token exchange request to: \(url)")
        print("🔐 SoundCloud: Using PKCE verifier (length: \(verifier.count))")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                print("🔐 SoundCloud: Token exchange response status: \(httpResponse.statusCode)")
            }

            if let responseString = String(data: data, encoding: .utf8) {
                print("🔐 SoundCloud: Token exchange response: \(responseString)")
            }

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                print("🔐 SoundCloud: Parsed JSON keys: \(json.keys)")

                // Extract access_token, refresh_token, and expires_in
                if let token = json["access_token"] as? String {
                    let refresh = json["refresh_token"] as? String
                    let expiresIn = json["expires_in"] as? Int ?? 3600 // Default to 1 hour if not provided

                    print("✅ SoundCloud: Successfully got access token")
                    print("✅ SoundCloud: Refresh token present: \(refresh != nil)")
                    print("✅ SoundCloud: Token expires in: \(expiresIn) seconds")

                    await MainActor.run {
                        self.accessToken = token
                        self.refreshToken = refresh
                        self.tokenExpiry = Date().addingTimeInterval(TimeInterval(expiresIn))
                        self.isAuthenticated = true
                        self.saveAllTokens(accessToken: token, refreshToken: refresh, expiry: self.tokenExpiry)
                        print("✅ SoundCloud: All tokens saved and authenticated")
                    }

                    // Clear the code verifier after successful exchange
                    self.codeVerifier = nil
                    return true
                } else {
                    print("❌ SoundCloud: No access_token in response")
                    if let error = json["error"] as? String {
                        print("❌ SoundCloud: Error in response: \(error)")
                    }
                    if let errorDescription = json["error_description"] as? String {
                        print("❌ SoundCloud: Error description: \(errorDescription)")
                    }
                }
            } else {
                print("❌ SoundCloud: Failed to parse JSON response")
            }
        } catch {
            print("❌ SoundCloud: Token exchange failed with error: \(error)")
        }

        return false
    }

    /// Refresh the access token using the refresh token
    func refreshAccessToken() async -> Bool {
        guard let refresh = refreshToken else {
            print("❌ SoundCloud: No refresh token available")
            return false
        }

        print("🔄 SoundCloud: Refreshing access token...")

        guard let url = URL(string: "https://secure.soundcloud.com/oauth/token") else {
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30

        let parameters = [
            "grant_type": "refresh_token",
            "client_id": clientID,
            "client_secret": clientSecret,
            "refresh_token": refresh
        ]

        let bodyString = parameters.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        request.httpBody = bodyString.data(using: .utf8)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                print("🔄 SoundCloud: Refresh response status: \(httpResponse.statusCode)")

                if httpResponse.statusCode == 401 || httpResponse.statusCode == 400 {
                    print("❌ SoundCloud: Refresh token is invalid or expired")
                    return false
                }
            }

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                // IMPORTANT: Each refresh token can only be used ONCE
                // SoundCloud returns a NEW refresh token with each refresh
                if let newToken = json["access_token"] as? String {
                    let newRefresh = json["refresh_token"] as? String
                    let expiresIn = json["expires_in"] as? Int ?? 3600

                    print("✅ SoundCloud: Token refreshed successfully")
                    print("✅ SoundCloud: New refresh token received: \(newRefresh != nil)")

                    await MainActor.run {
                        self.accessToken = newToken
                        // Update refresh token (it rotates with each use)
                        if let newRefresh = newRefresh {
                            self.refreshToken = newRefresh
                        }
                        self.tokenExpiry = Date().addingTimeInterval(TimeInterval(expiresIn))
                        self.saveAllTokens(accessToken: newToken, refreshToken: self.refreshToken, expiry: self.tokenExpiry)
                    }

                    return true
                } else {
                    print("❌ SoundCloud: No access_token in refresh response")
                    if let error = json["error"] as? String {
                        print("❌ SoundCloud: Error: \(error)")
                    }
                }
            }
        } catch {
            print("❌ SoundCloud: Token refresh failed: \(error)")
        }

        return false
    }

    /// Ensure we have a valid token before making API calls, refreshing if needed
    func ensureValidToken() async -> Bool {
        if accessToken == nil {
            print("❌ SoundCloud: No access token available")
            return false
        }

        if tokenNeedsRefresh {
            print("🔄 SoundCloud: Token expiring soon or expired, refreshing...")
            if refreshToken != nil {
                return await refreshAccessToken()
            } else {
                print("⚠️ SoundCloud: No refresh token, cannot auto-refresh")
                return true // Still try with current token
            }
        }

        return true
    }
    
    func logout() {
        accessToken = nil
        refreshToken = nil
        tokenExpiry = nil
        isAuthenticated = false

        // Remove access token from all storage locations
        deleteFromKeychain(key: tokenKey)
        UserDefaults.standard.removeObject(forKey: tokenKey)
        NSUbiquitousKeyValueStore.default.removeObject(forKey: tokenKey)

        // Remove refresh token from Keychain
        deleteFromKeychain(key: refreshTokenKey)

        // Remove token expiry
        UserDefaults.standard.removeObject(forKey: tokenExpiryKey)

        NSUbiquitousKeyValueStore.default.synchronize()

        print("🗑️ SoundCloud: Cleared all tokens from Keychain, local, and iCloud storage")
    }

    // MARK: - API Calls

    /// Validates that the current token is still working (returns detailed result)
    func validateTokenWithResult() async -> TokenValidationResult {
        guard let token = accessToken, !token.isEmpty else {
            print("❌ SoundCloud: No token to validate")
            return .invalid
        }

        print("🔍 SoundCloud: Validating token...")

        // Make a simple API call to check if token is valid
        guard let url = URL(string: "https://api.soundcloud.com/me") else {
            return .networkError
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode == 200 {
                    print("✅ SoundCloud: Token is valid")
                    return .valid
                } else if httpResponse.statusCode == 401 {
                    print("❌ SoundCloud: Token is invalid (401)")
                    return .invalid
                } else {
                    print("⚠️ SoundCloud: Token validation returned status \(httpResponse.statusCode)")
                    // Treat other HTTP errors as network issues (token might still be valid)
                    return .networkError
                }
            }
        } catch {
            print("⚠️ SoundCloud: Token validation failed with error: \(error.localizedDescription)")
            // Network error - don't assume token is invalid
            return .networkError
        }

        return .networkError
    }

    /// Validates that the current token is still working (simple bool for backward compatibility)
    func validateToken() async -> Bool {
        let result = await validateTokenWithResult()
        switch result {
        case .valid:
            return true
        case .invalid:
            return false
        case .networkError:
            // On network error, assume token is still valid (don't force re-auth)
            return true
        }
    }

    func fetchAllTracks() async throws -> [SoundCloudTrack] {
        print("🎵 SoundCloud: Fetching tracks from likes and playlists...")
        print("🎵 SoundCloud: Token present: \(accessToken != nil), authenticated: \(isAuthenticated)")

        // Validate token first
        if accessToken == nil || accessToken?.isEmpty == true {
            print("❌ SoundCloud: No access token available")
            throw SoundCloudError.notAuthenticated
        }

        // Fetch likes and playlists independently - don't fail if one fails
        var likes: [SoundCloudTrack] = []
        var playlists: [SoundCloudTrack] = []
        var likesError: Error?
        var playlistsError: Error?

        // Try to fetch likes
        do {
            likes = try await fetchLikes()
            print("✅ SoundCloud: Successfully fetched \(likes.count) liked tracks")
        } catch {
            print("⚠️ SoundCloud: Failed to fetch likes: \(error.localizedDescription)")
            likesError = error
            // Continue with empty likes array
        }

        // Try to fetch playlist tracks
        do {
            playlists = try await fetchPlaylistTracks()
            print("✅ SoundCloud: Successfully fetched \(playlists.count) playlist tracks")
        } catch {
            print("⚠️ SoundCloud: Failed to fetch playlists: \(error.localizedDescription)")
            playlistsError = error
            // Continue with empty playlists array
        }

        // If both failed with actual errors, throw the most relevant error
        // Only throw if there were actual errors - empty results with no errors is valid
        if likes.isEmpty && playlists.isEmpty && (likesError != nil || playlistsError != nil) {
            print("❌ SoundCloud: Both likes and playlists failed to load")

            // Prioritize showing specific errors since those are actionable
            if let likesErr = likesError as? SoundCloudError {
                print("❌ SoundCloud: Throwing likes error: \(likesErr)")
                throw likesErr
            }
            if let playlistsErr = playlistsError as? SoundCloudError {
                print("❌ SoundCloud: Throwing playlists error: \(playlistsErr)")
                throw playlistsErr
            }

            // Fall back to the first error we got
            if let firstError = likesError ?? playlistsError {
                print("❌ SoundCloud: Throwing first error: \(firstError)")
                throw firstError
            }
        }

        // If we get here with empty results but no errors, just return empty (user has no tracks meeting criteria)
        if likes.isEmpty && playlists.isEmpty {
            print("⚠️ SoundCloud: No tracks found meeting criteria (no errors)")
        }

        // Combine and deduplicate by track ID
        var trackDict: [Int: SoundCloudTrack] = [:]

        for track in likes {
            trackDict[track.id] = track
        }

        for track in playlists {
            trackDict[track.id] = track
        }

        let allTracks = Array(trackDict.values)
        print("✅ SoundCloud: Combined \(likes.count) liked tracks + \(playlists.count) playlist tracks = \(allTracks.count) unique tracks")

        return allTracks
    }

    func fetchLikes() async throws -> [SoundCloudTrack] {
        // Ensure we have a valid token (auto-refresh if needed)
        guard await ensureValidToken() else {
            print("❌ SoundCloud: Failed to ensure valid token")
            throw SoundCloudError.notAuthenticated
        }

        guard let token = accessToken else {
            print("❌ SoundCloud: Not authenticated - no access token")
            throw SoundCloudError.notAuthenticated
        }

        print("🔑 SoundCloud: Using token: \(String(token.prefix(10)))...")
        print("🔑 SoundCloud: Token length: \(token.count)")

        var allLikedTracks: [SoundCloudTrack] = []
        var nextHref: String? = "https://api.soundcloud.com/me/likes/tracks?limit=200&access=playable"
        var pageCount = 0

        // Paginate through all liked tracks
        while let urlString = nextHref {
            pageCount += 1
            print("🔍 SoundCloud: Fetching likes page \(pageCount) from \(urlString)")

            guard let url = URL(string: urlString) else {
                print("❌ SoundCloud: Invalid URL: \(urlString)")
                break
            }

            var request = URLRequest(url: url)
            request.timeoutInterval = 60
            request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            do {
                let (data, response) = try await URLSession.shared.data(for: request)

                if let httpResponse = response as? HTTPURLResponse {
                    print("📡 SoundCloud: Page \(pageCount) status: \(httpResponse.statusCode)")

                    if let responseString = String(data: data, encoding: .utf8) {
                        print("📡 SoundCloud: Response body (first 500 chars): \(String(responseString.prefix(500)))")
                    }

                    if httpResponse.statusCode == 401 {
                        print("❌ SoundCloud: Unauthorized (401) - token may be invalid or expired")
                        throw SoundCloudError.notAuthenticated
                    } else if httpResponse.statusCode != 200 {
                        if let responseString = String(data: data, encoding: .utf8) {
                            print("❌ SoundCloud: Error response: \(responseString)")
                        }
                        throw SoundCloudError.networkError
                    }
                }

                // Try to parse as wrapper type first (collection + next_href)
                // If that fails, try as direct array
                var tracks: [SoundCloudTrack] = []
                var nextPageHref: String? = nil

                // First, try parsing as the likes response wrapper
                if let likesResponse = try? JSONDecoder().decode(SoundCloudLikesResponse.self, from: data) {
                    tracks = likesResponse.collection.compactMap { $0.track }
                    nextPageHref = likesResponse.nextHref
                    print("✅ SoundCloud: Parsed as collection wrapper")
                }
                // If that fails, try parsing as a direct array of tracks
                else if let directTracks = try? JSONDecoder().decode([SoundCloudTrack].self, from: data) {
                    tracks = directTracks
                    nextPageHref = nil // No pagination with direct array
                    print("✅ SoundCloud: Parsed as direct track array")
                }
                // Try parsing with a generic structure to find collection
                else if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let collection = json["collection"] as? [[String: Any]] {
                        // It's a collection but maybe the track structure is different
                        print("📋 SoundCloud: Found collection with \(collection.count) items")

                        // Try to decode each track individually
                        for item in collection {
                            // Check if this is a like wrapper (has "track" key) or direct track
                            let trackData: Data
                            if let trackDict = item["track"] as? [String: Any] {
                                trackData = try JSONSerialization.data(withJSONObject: trackDict)
                            } else {
                                trackData = try JSONSerialization.data(withJSONObject: item)
                            }

                            if let track = try? JSONDecoder().decode(SoundCloudTrack.self, from: trackData) {
                                tracks.append(track)
                            }
                        }

                        nextPageHref = json["next_href"] as? String
                        print("✅ SoundCloud: Manually parsed \(tracks.count) tracks")
                    } else {
                        print("❌ SoundCloud: JSON doesn't have collection key")
                        print("❌ SoundCloud: Keys found: \(json.keys)")
                        throw SoundCloudError.networkError
                    }
                }
                else {
                    print("❌ SoundCloud: Could not parse response in any format")
                    throw SoundCloudError.networkError
                }

                allLikedTracks.append(contentsOf: tracks)
                print("✅ SoundCloud: Page \(pageCount) fetched \(tracks.count) tracks (total: \(allLikedTracks.count))")

                // Move to next page
                nextHref = nextPageHref

            } catch let decodingError as DecodingError {
                print("❌ SoundCloud: Decoding error: \(decodingError)")

                switch decodingError {
                case .keyNotFound(let key, let context):
                    print("❌ SoundCloud: Key '\(key.stringValue)' not found at: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))")
                case .typeMismatch(let type, let context):
                    print("❌ SoundCloud: Type mismatch for \(type) at: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))")
                case .valueNotFound(let type, let context):
                    print("❌ SoundCloud: Value of type \(type) not found at: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))")
                case .dataCorrupted(let context):
                    print("❌ SoundCloud: Data corrupted at: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))")
                @unknown default:
                    print("❌ SoundCloud: Unknown decoding error")
                }

                throw SoundCloudError.networkError

            } catch let urlError as URLError {
                print("❌ SoundCloud: URLError: \(urlError.localizedDescription)")

                switch urlError.code {
                case .cancelled:
                    throw SoundCloudError.requestCancelled
                case .timedOut:
                    throw SoundCloudError.timeout
                case .notConnectedToInternet:
                    throw SoundCloudError.noInternet
                default:
                    throw SoundCloudError.networkError
                }
            } catch {
                print("❌ SoundCloud: Unexpected error: \(error)")
                throw SoundCloudError.networkError
            }
        }

        print("✅ SoundCloud: Fetched \(allLikedTracks.count) total liked tracks from \(pageCount) pages")

        // Log access levels for debugging
        let accessCounts = allLikedTracks.reduce(into: [:]) { counts, track in
            counts[track.access ?? "nil", default: 0] += 1
        }
        print("✅ SoundCloud: Access levels: \(accessCounts)")

        // Log durations for debugging
        if !allLikedTracks.isEmpty {
            let durations = allLikedTracks.prefix(5).map { "\($0.title): \(Int($0.durationInSeconds))s (access: \($0.access ?? "nil"))" }
            print("✅ SoundCloud: Sample tracks: \(durations.joined(separator: ", "))")
        }

        // Filter to tracks 1 hour or longer (3600 seconds) AND streamable
        let longTracks = allLikedTracks.filter { track in
            let isLongEnough = track.durationInSeconds >= 3600
            let isStreamable = track.isStreamable
            return isLongEnough && isStreamable
        }
        print("✅ SoundCloud: Filtered to \(longTracks.count) streamable tracks over 1 hour (from \(allLikedTracks.count) total)")

        return longTracks
    }

    /// Fetch popular/trending tracks this week (DJ mixes over 1 hour)
    /// Uses a single optimized API request to minimize rate limiting
    func fetchPopularThisWeek() async throws -> [SoundCloudTrack] {
        // Ensure we have a valid token (auto-refresh if needed)
        guard await ensureValidToken() else {
            print("❌ SoundCloud: Failed to ensure valid token")
            throw SoundCloudError.notAuthenticated
        }

        guard let token = accessToken else {
            print("❌ SoundCloud: Not authenticated - no access token")
            throw SoundCloudError.notAuthenticated
        }

        print("🔥 SoundCloud: Fetching popular tracks this week...")

        // Use a single broad query to minimize API requests
        // SoundCloud's search is flexible - one good query is better than many
        let query = "DJ mix set"
        guard let encodedQuery = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            throw SoundCloudError.invalidURL
        }

        // Simple search URL - duration filtering done client-side for reliability
        // SoundCloud API duration filters can be unreliable
        let urlString = "https://api.soundcloud.com/tracks?q=\(encodedQuery)&limit=100&access=playable"

        guard let url = URL(string: urlString) else {
            print("⚠️ SoundCloud: Invalid search URL")
            throw SoundCloudError.invalidURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var allTracks: [SoundCloudTrack] = []

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                print("📡 SoundCloud: Popular search status: \(httpResponse.statusCode)")

                if httpResponse.statusCode == 401 {
                    throw SoundCloudError.notAuthenticated
                } else if httpResponse.statusCode != 200 {
                    throw SoundCloudError.networkError
                }
            }

            // Try to parse with collection wrapper first
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let collection = json["collection"] as? [[String: Any]] {
                let collectionData = try JSONSerialization.data(withJSONObject: collection)
                let tracks = try JSONDecoder().decode([SoundCloudTrack].self, from: collectionData)
                allTracks = tracks
                print("✅ SoundCloud: Found \(tracks.count) tracks from search")
            } else {
                // Try direct array
                let tracks = try JSONDecoder().decode([SoundCloudTrack].self, from: data)
                allTracks = tracks
                print("✅ SoundCloud: Found \(tracks.count) tracks from search")
            }

        } catch let urlError as URLError {
            print("❌ SoundCloud: URLError: \(urlError.localizedDescription)")
            switch urlError.code {
            case .cancelled:
                throw SoundCloudError.requestCancelled
            case .timedOut:
                throw SoundCloudError.timeout
            case .notConnectedToInternet:
                throw SoundCloudError.noInternet
            default:
                throw SoundCloudError.networkError
            }
        } catch {
            print("⚠️ SoundCloud: Error searching: \(error.localizedDescription)")
            throw error
        }

        // Filter client-side for 1hr+ streamable tracks
        let filteredTracks = allTracks.filter { track in
            track.durationInSeconds >= 3600 && track.isStreamable
        }

        // Sort by playback count (most popular first)
        let sortedTracks = filteredTracks.sorted { ($0.playbackCount ?? 0) > ($1.playbackCount ?? 0) }

        print("✅ SoundCloud: Found \(sortedTracks.count) popular tracks (1hr+) from \(allTracks.count) total")
        return sortedTracks
    }

    func fetchPlaylistTracks() async throws -> [SoundCloudTrack] {
        // Ensure we have a valid token (auto-refresh if needed)
        guard await ensureValidToken() else {
            print("❌ SoundCloud: Failed to ensure valid token")
            throw SoundCloudError.notAuthenticated
        }

        guard let token = accessToken else {
            print("❌ SoundCloud: Not authenticated - no access token")
            throw SoundCloudError.notAuthenticated
        }

        print("📋 SoundCloud: Fetching user playlists with pagination...")

        var allPlaylists: [SoundCloudPlaylist] = []
        var nextHref: String? = "https://api.soundcloud.com/me/playlists?limit=200"
        var pageCount = 0
        let maxPages = 10 // Safety limit to prevent infinite loops

        // Paginate through all playlists
        while let urlString = nextHref, pageCount < maxPages {
            pageCount += 1
            print("📋 SoundCloud: Fetching playlists page \(pageCount)...")

            guard let url = URL(string: urlString) else {
                print("❌ SoundCloud: Invalid playlists URL: \(urlString)")
                break
            }

            var request = URLRequest(url: url)
            request.timeoutInterval = 60 // Increased from 30 to 60 seconds
            request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            do {
                let (data, response) = try await URLSession.shared.data(for: request)

                if let httpResponse = response as? HTTPURLResponse {
                    print("📡 SoundCloud: Playlists page \(pageCount) response status: \(httpResponse.statusCode)")

                    if httpResponse.statusCode == 401 {
                        print("❌ SoundCloud: Unauthorized for playlists (401) - token may be invalid or expired")

                        // DON'T automatically logout - let the user manually re-authenticate
                        // This prevents losing the token on transient network errors
                        print("⚠️ SoundCloud: 401 received but NOT logging out automatically - user can manually reconnect if needed")

                        throw SoundCloudError.notAuthenticated
                    } else if httpResponse.statusCode == 403 {
                        print("❌ SoundCloud: Access forbidden (403) - account may not have access to playlists")
                        throw SoundCloudError.networkError
                    } else if httpResponse.statusCode != 200 {
                        print("❌ SoundCloud: Playlists request failed with status \(httpResponse.statusCode)")
                        throw SoundCloudError.networkError
                    }
                }

                // Parse response which includes playlists and pagination
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    // Response has pagination wrapper
                    if let playlistsArray = json["collection"] as? [[String: Any]] {
                        let playlistsData = try JSONSerialization.data(withJSONObject: playlistsArray)
                        let playlists = try JSONDecoder().decode([SoundCloudPlaylist].self, from: playlistsData)
                        print("✅ SoundCloud: Page \(pageCount) has \(playlists.count) playlists")
                        allPlaylists.append(contentsOf: playlists)

                        // Check for next page
                        nextHref = json["next_href"] as? String
                        if nextHref != nil {
                            print("📋 SoundCloud: Found next page URL, continuing pagination...")
                        } else {
                            print("✅ SoundCloud: No more pages, stopping pagination")
                        }
                    } else {
                        // Direct array response (older API format or no pagination)
                        let playlists = try JSONDecoder().decode([SoundCloudPlaylist].self, from: data)
                        print("✅ SoundCloud: Page \(pageCount) has \(playlists.count) playlists (no pagination)")
                        allPlaylists.append(contentsOf: playlists)
                        nextHref = nil // Stop pagination
                    }
                } else {
                    // Try parsing as direct array
                    let playlists = try JSONDecoder().decode([SoundCloudPlaylist].self, from: data)
                    print("✅ SoundCloud: Page \(pageCount) has \(playlists.count) playlists (direct array)")
                    allPlaylists.append(contentsOf: playlists)
                    nextHref = nil // Stop pagination
                }

            } catch {
                print("⚠️ SoundCloud: Failed to fetch playlists page \(pageCount): \(error)")
                break
            }
        }

        print("✅ SoundCloud: Fetched total of \(allPlaylists.count) playlists across \(pageCount) pages")

        // Log all playlist names for debugging
        if !allPlaylists.isEmpty {
            print("📋 SoundCloud: Playlist names:")
            for (index, playlist) in allPlaylists.enumerated() {
                print("  \(index + 1). \(playlist.title) (ID: \(playlist.id), tracks: \(playlist.trackCount ?? 0))")
            }
        }

        // Now fetch tracks from each playlist with pagination
        var allPlaylistTracks: [SoundCloudTrack] = []

        for (index, playlist) in allPlaylists.enumerated() {
            print("📋 SoundCloud: [\(index + 1)/\(allPlaylists.count)] Fetching tracks for playlist '\(playlist.title)' (ID: \(playlist.id))...")

            var playlistTracks: [SoundCloudTrack] = []
            var trackNextHref: String? = "https://api.soundcloud.com/playlists/\(playlist.id)/tracks?limit=200&access=playable"
            var trackPageCount = 0
            let maxTrackPages = 5 // Limit pages per playlist

            while let trackUrlString = trackNextHref, trackPageCount < maxTrackPages {
                trackPageCount += 1

                guard let trackUrl = URL(string: trackUrlString) else {
                    print("❌ SoundCloud: Invalid track URL: \(trackUrlString)")
                    break
                }

                var trackRequest = URLRequest(url: trackUrl)
                trackRequest.timeoutInterval = 60 // Increased from 30 to 60 seconds
                trackRequest.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
                trackRequest.setValue("application/json", forHTTPHeaderField: "Accept")

                do {
                    let (trackData, trackResponse) = try await URLSession.shared.data(for: trackRequest)

                    if let httpResponse = trackResponse as? HTTPURLResponse {
                        if httpResponse.statusCode == 200 {
                            // Try parsing with pagination wrapper first
                            if let trackJson = try? JSONSerialization.jsonObject(with: trackData) as? [String: Any],
                               let tracksArray = trackJson["collection"] as? [[String: Any]] {
                                let tracksJsonData = try JSONSerialization.data(withJSONObject: tracksArray)
                                let tracks = try JSONDecoder().decode([SoundCloudTrack].self, from: tracksJsonData)
                                print("✅ SoundCloud: Page \(trackPageCount) of '\(playlist.title)': \(tracks.count) tracks")
                                playlistTracks.append(contentsOf: tracks)

                                trackNextHref = trackJson["next_href"] as? String
                            } else {
                                // Direct array response
                                let tracks = try JSONDecoder().decode([SoundCloudTrack].self, from: trackData)
                                print("✅ SoundCloud: '\(playlist.title)': \(tracks.count) tracks (direct array)")
                                playlistTracks.append(contentsOf: tracks)
                                trackNextHref = nil
                            }
                        } else if httpResponse.statusCode == 401 {
                            print("❌ SoundCloud: Unauthorized (401) fetching tracks for '\(playlist.title)' - token may be expired")
                            // Stop trying this playlist but continue with others
                            break
                        } else if httpResponse.statusCode == 404 {
                            print("⚠️ SoundCloud: Playlist '\(playlist.title)' not found (404) - may have been deleted")
                            // Skip this playlist entirely
                            break
                        } else if httpResponse.statusCode == 403 {
                            print("⚠️ SoundCloud: Access forbidden (403) for '\(playlist.title)' - may be private or geo-blocked")
                            // Skip this playlist
                            break
                        } else {
                            print("⚠️ SoundCloud: HTTP \(httpResponse.statusCode) fetching tracks for '\(playlist.title)' page \(trackPageCount)")
                            // For other errors, try to continue with what we have
                            break
                        }
                    } else {
                        print("⚠️ SoundCloud: No HTTP response for '\(playlist.title)' page \(trackPageCount)")
                        break
                    }
                } catch {
                    print("⚠️ SoundCloud: Error fetching tracks for '\(playlist.title)' page \(trackPageCount): \(error.localizedDescription)")
                    // Continue even if one page fails - we might have gotten some tracks
                    break
                }
            }

            print("✅ SoundCloud: Total tracks in '\(playlist.title)': \(playlistTracks.count)")

            // Analyze track durations and access levels
            if !playlistTracks.isEmpty {
                let shortTracks = playlistTracks.filter { $0.durationInSeconds < 3600 }
                let longButNotStreamable = playlistTracks.filter { $0.durationInSeconds >= 3600 && !$0.isStreamable }
                let longAndStreamable = playlistTracks.filter { $0.durationInSeconds >= 3600 && $0.isStreamable }

                print("  📊 Analysis for '\(playlist.title)':")
                print("    - Tracks under 1hr: \(shortTracks.count)")
                print("    - Tracks 1hr+ but not streamable: \(longButNotStreamable.count)")
                print("    - Tracks 1hr+ and streamable: \(longAndStreamable.count)")

                // Show sample of filtered out tracks
                if !longButNotStreamable.isEmpty {
                    print("    ⚠️ Sample non-streamable tracks (1hr+):")
                    for track in longButNotStreamable.prefix(3) {
                        print("      - \(track.title) (\(Int(track.durationInSeconds/60))m, access: \(track.access ?? "nil"))")
                    }
                }

                // Show durations of short tracks
                if !shortTracks.isEmpty && shortTracks.contains(where: { $0.durationInSeconds > 1800 }) {
                    let longishTracks = shortTracks.filter { $0.durationInSeconds > 1800 }.prefix(3)
                    if !longishTracks.isEmpty {
                        print("    📏 Sample tracks 30-60min:")
                        for track in longishTracks {
                            print("      - \(track.title) (\(Int(track.durationInSeconds/60))m)")
                        }
                    }
                }
            }

            // Filter for long tracks (1hr+) and streamable
            let longTracks = playlistTracks.filter { track in
                track.durationInSeconds >= 3600 && track.isStreamable
            }
            print("✅ SoundCloud: \(longTracks.count) streamable long tracks (1hr+) in '\(playlist.title)'")

            allPlaylistTracks.append(contentsOf: longTracks)
        }

        print("✅ SoundCloud: Total playlist tracks across all playlists: \(allPlaylistTracks.count)")
        return allPlaylistTracks
    }

    func fetchArtwork(for track: SoundCloudTrack) async -> UIImage? {
        // First try to get artwork from SoundCloud
        if let artworkURLString = track.artworkURL,
           var artworkURL = URL(string: artworkURLString) {

            // Replace size parameter for larger artwork
            let urlString = artworkURLString.replacingOccurrences(of: "large.jpg", with: "t500x500.jpg")
            if let largeURL = URL(string: urlString) {
                artworkURL = largeURL
            }

            do {
                let (data, _) = try await URLSession.shared.data(from: artworkURL)
                if let image = UIImage(data: data) {
                    return image
                }
            } catch {
                print("⚠️ Failed to load SoundCloud artwork: \(error)")
            }
        }

        // If no artwork from SoundCloud, search Google Images
        print("🔍 No artwork for '\(track.title)' - searching Google Images...")
        return await searchGoogleImagesForArtwork(track: track)
    }

    private func searchGoogleImagesForArtwork(track: SoundCloudTrack) async -> UIImage? {
        print("🔍 Starting artwork search for '\(track.title)'")

        // Try to fetch from SoundCloud's CDN with different patterns first
        let cdnPatterns = [
            "https://i1.sndcdn.com/artworks-\(track.id)-t500x500.jpg",
            "https://i1.sndcdn.com/avatars-\(track.user?.id ?? 0)-t500x500.jpg"
        ]

        for pattern in cdnPatterns {
            print("🔍 Trying CDN pattern: \(pattern)")
            if let url = URL(string: pattern) {
                do {
                    let (data, _) = try await URLSession.shared.data(from: url)
                    if let image = UIImage(data: data) {
                        print("✅ Found artwork from CDN pattern: \(pattern)")
                        return image
                    }
                } catch {
                    print("⚠️ CDN pattern failed: \(error.localizedDescription)")
                    continue
                }
            }
        }

        // Search Google Images using Custom Search API
        // Try artist name first, then track title as fallback
        var searchQueries: [String] = []
        if let username = track.user?.username {
            searchQueries.append("\(username) artist photo")
        }
        searchQueries.append("\(track.title) soundcloud music")

        guard !searchQueries.isEmpty else {
            print("⚠️ No search terms available")
            return nil
        }

        for searchTerms in searchQueries {
            guard let encodedQuery = searchTerms.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
                print("⚠️ Failed to encode search query: '\(searchTerms)'")
                continue
            }

            // Use Google Custom Search API with image type and format filters
            let googleSearchURL = "https://www.googleapis.com/customsearch/v1?key=\(googleAPIKey)&cx=\(googleSearchEngineID)&q=\(encodedQuery)&searchType=image&imgType=photo&fileType=jpg,png&num=3"
            print("🔍 Searching Google Images for: '\(searchTerms)'")

            do {
                guard let url = URL(string: googleSearchURL) else {
                    print("⚠️ Invalid search URL")
                    continue
                }

                let (data, response) = try await URLSession.shared.data(from: url)

                if let httpResponse = response as? HTTPURLResponse {
                    print("📡 Google API response status: \(httpResponse.statusCode)")

                    // Log response for debugging
                    if httpResponse.statusCode != 200 {
                        if let responseString = String(data: data, encoding: .utf8) {
                            print("📡 Google API error response: \(responseString)")
                        }
                        continue
                    }
                }

                // Parse JSON response
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    // Check for API errors
                    if let error = json["error"] as? [String: Any],
                       let message = error["message"] as? String {
                        print("⚠️ Google API error: \(message)")
                        continue
                    }

                    if let items = json["items"] as? [[String: Any]] {
                        print("🔍 Found \(items.count) image results from Google")

                        // Try each result until we find a valid image
                        for (index, item) in items.enumerated() {
                            guard let imageLink = item["link"] as? String else { continue }

                            // Skip SVG images (UIImage can't parse them)
                            if imageLink.lowercased().hasSuffix(".svg") || imageLink.contains("image/svg") {
                                print("⚠️ Skipping SVG image: \(imageLink)")
                                continue
                            }

                            print("🔍 Trying image \(index + 1): \(imageLink)")

                            // Download and validate the image
                            if let imageURL = URL(string: imageLink) {
                                do {
                                    let (imageData, response) = try await URLSession.shared.data(from: imageURL)

                                    // Check content type
                                    if let httpResponse = response as? HTTPURLResponse,
                                       let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type"),
                                       contentType.contains("svg") {
                                        print("⚠️ Skipping SVG content type: \(contentType)")
                                        continue
                                    }

                                    if let image = UIImage(data: imageData) {
                                        print("✅ Downloaded artwork from Google (size: \(image.size))")
                                        if image.size.width >= 200 && image.size.height >= 200 {
                                            return image
                                        } else {
                                            print("⚠️ Image too small (\(image.size)), trying next result")
                                        }
                                    }
                                } catch {
                                    print("⚠️ Failed to download image \(index + 1): \(error.localizedDescription)")
                                }
                            }
                        }
                        print("⚠️ No valid images in Google results for '\(searchTerms)'")
                    } else {
                        print("⚠️ No 'items' in Google response")
                        if let jsonString = String(data: data, encoding: .utf8) {
                            print("📡 Full response: \(jsonString.prefix(500))...")
                        }
                    }
                } else {
                    print("⚠️ Failed to parse Google response as JSON")
                }
            } catch {
                print("⚠️ Google search request failed: \(error.localizedDescription)")
            }
        }

        print("⚠️ No artwork found for '\(track.title)' after trying all methods")
        return nil
    }
    
    func getStreamURL(for track: SoundCloudTrack) -> URL? {
        guard let streamURL = track.streamURL,
              let token = accessToken else {
            return nil
        }

        var components = URLComponents(string: streamURL)
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "oauth_token", value: token)
        ]

        return components?.url
    }

    // MARK: - Like/Unlike Track

    /// Like a track on SoundCloud
    func likeTrack(_ trackId: Int) async throws {
        guard await ensureValidToken() else {
            print("❌ SoundCloud: Failed to ensure valid token for liking")
            throw SoundCloudError.notAuthenticated
        }

        guard let token = accessToken else {
            throw SoundCloudError.notAuthenticated
        }

        let urlString = "https://api.soundcloud.com/me/favorites/\(trackId)"
        guard let url = URL(string: urlString) else {
            throw SoundCloudError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = 30
        request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode == 200 || httpResponse.statusCode == 201 {
                    print("✅ SoundCloud: Liked track \(trackId)")
                } else if httpResponse.statusCode == 401 {
                    throw SoundCloudError.notAuthenticated
                } else {
                    print("❌ SoundCloud: Like failed with status \(httpResponse.statusCode)")
                    throw SoundCloudError.networkError
                }
            }
        } catch let urlError as URLError {
            switch urlError.code {
            case .cancelled:
                throw SoundCloudError.requestCancelled
            case .timedOut:
                throw SoundCloudError.timeout
            case .notConnectedToInternet:
                throw SoundCloudError.noInternet
            default:
                throw SoundCloudError.networkError
            }
        }
    }

    /// Unlike a track on SoundCloud
    func unlikeTrack(_ trackId: Int) async throws {
        guard await ensureValidToken() else {
            print("❌ SoundCloud: Failed to ensure valid token for unliking")
            throw SoundCloudError.notAuthenticated
        }

        guard let token = accessToken else {
            throw SoundCloudError.notAuthenticated
        }

        let urlString = "https://api.soundcloud.com/me/favorites/\(trackId)"
        guard let url = URL(string: urlString) else {
            throw SoundCloudError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.timeoutInterval = 30
        request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode == 200 || httpResponse.statusCode == 204 {
                    print("✅ SoundCloud: Unliked track \(trackId)")
                } else if httpResponse.statusCode == 401 {
                    throw SoundCloudError.notAuthenticated
                } else {
                    print("❌ SoundCloud: Unlike failed with status \(httpResponse.statusCode)")
                    throw SoundCloudError.networkError
                }
            }
        } catch let urlError as URLError {
            switch urlError.code {
            case .cancelled:
                throw SoundCloudError.requestCancelled
            case .timedOut:
                throw SoundCloudError.timeout
            case .notConnectedToInternet:
                throw SoundCloudError.noInternet
            default:
                throw SoundCloudError.networkError
            }
        }
    }

    /// Check if a track is liked by the user
    func isTrackLiked(_ trackId: Int) async -> Bool {
        guard let token = accessToken else {
            return false
        }

        let urlString = "https://api.soundcloud.com/me/favorites/\(trackId)"
        guard let url = URL(string: urlString) else {
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                // 200 = liked, 404 = not liked
                return httpResponse.statusCode == 200
            }
        } catch {
            print("⚠️ SoundCloud: Error checking like status: \(error)")
        }

        return false
    }
}

enum SoundCloudError: Error, Equatable {
    case notAuthenticated
    case invalidURL
    case networkError
    case requestCancelled
    case timeout
    case noInternet

    var localizedDescription: String {
        switch self {
        case .notAuthenticated:
            return "Not authenticated with SoundCloud"
        case .invalidURL:
            return "Invalid API URL"
        case .networkError:
            return "Network request failed"
        case .requestCancelled:
            return "Request was cancelled"
        case .timeout:
            return "Request timed out - please try again"
        case .noInternet:
            return "No internet connection"
        }
    }
}