import Combine
import CryptoKit
import Security
import Foundation

@MainActor
final class SoundCloudService: ObservableObject {
    static let shared = SoundCloudService()
    private let clientID = "eghdP7g2b4pUId22Cv1St5Z51WVpEe5C"
    private let redirectURI = "cue://soundcloud/callback"
    private let keychainService = "com.cue.soundcloud"
    private var pendingLogin: (state: String, verifier: String)?
    private var refreshTask: Task<Tokens, Error>?
    private var session: Tokens?
    @Published private(set) var isAuthenticated = false
    @Published private(set) var likedIDs = Set<Int>()

    struct Tokens: Codable {
        let access: String
        let refresh: String?
        let expires: Date?
    }

    private init() {
        if let data = readKeychain("session"),
           let tokens = try? JSONDecoder().decode(Tokens.self, from: data) {
            session = tokens
        } else {
            let legacyAccess = readKeychain("soundcloud_access_token").flatMap { String(data: $0, encoding: .utf8) }
                ?? NSUbiquitousKeyValueStore.default.string(forKey: "soundcloud_access_token")
            if let legacyAccess, !legacyAccess.isEmpty {
                let refresh = readKeychain("soundcloud_refresh_token").flatMap { String(data: $0, encoding: .utf8) }
                let expiry = UserDefaults.standard.object(forKey: "soundcloud_token_expiry") as? Date
                let legacy = Tokens(access: legacyAccess, refresh: refresh, expires: expiry)
                session = legacy
                if (try? store(legacy)) != nil { clearLegacy() }
            }
        }
        isAuthenticated = session != nil
    }

    func getAuthorizationURL() throws -> URL {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw SoundCloudError.authFailed
        }
        func base64URL(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let verifier = base64URL(Data(bytes))
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = UUID().uuidString
        var url = URLComponents(string: "https://secure.soundcloud.com/authorize")!
        url.queryItems = ["client_id": clientID, "redirect_uri": redirectURI, "response_type": "code",
                          "code_challenge_method": "S256", "code_challenge": challenge, "state": state]
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        pendingLogin = (state, verifier)
        return url.url!
    }

    func cancelAuthorization() { pendingLogin = nil }

    @discardableResult
    func handleCallback(url: URL) async -> Bool {
        guard let pendingLogin, let parsed = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parsed.scheme == "cue", parsed.host == "soundcloud", parsed.path == "/callback",
              parsed.queryItems?.first(where: { $0.name == "state" })?.value == pendingLogin.state,
              let code = parsed.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty else { return false }
        self.pendingLogin = nil
        do {
            let tokens = try await exchange(["grant_type": "authorization_code", "code_verifier": pendingLogin.verifier, "code": code])
            try store(tokens)
            session = tokens
            isAuthenticated = true
            return true
        } catch {
            return false
        }
    }

    private func exchange(_ fields: [String: String]) async throws -> Tokens {
        var request = URLRequest(url: URL(string: "https://" + musicHost + "/soundcloud/token")!)
        request.httpMethod = "POST"
        request.setValue("ios", forHTTPHeaderField: "X-Cue-Client")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpBody = try JSONEncoder().encode(fields)
        struct Reply: Decodable {
            let access_token: String
            let refresh_token: String
            let expires_in: Double
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SoundCloudError.authFailed }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        return Tokens(access: reply.access_token, refresh: reply.refresh_token, expires: Date().addingTimeInterval(reply.expires_in))
    }

    private func token(forceRefresh: Bool = false) async throws -> String {
        guard let session else { throw SoundCloudError.authFailed }
        if !forceRefresh, session.expires.map({ $0 > Date().addingTimeInterval(60) }) ?? true {
            return session.access
        }
        guard let refresh = session.refresh else { throw SoundCloudError.authFailed }
        if let refreshTask { return try await refreshTask.value.access }
        let task = Task {
            let tokens = try await exchange(["grant_type": "refresh_token", "refresh_token": refresh])
            try Task.checkCancellation()
            guard self.session?.access == session.access else { throw CancellationError() }
            try store(tokens)
            self.session = tokens
            return tokens
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value.access
    }

    func logout() {
        refreshTask?.cancel()
        refreshTask = nil
        pendingLogin = nil
        session = nil
        likedIDs.removeAll()
        isAuthenticated = false
        SecItemDelete(query("session") as CFDictionary)
        clearLegacy()
    }

    private func clearLegacy() {
        for name in ["soundcloud_access_token", "soundcloud_refresh_token"] {
            SecItemDelete(query(name) as CFDictionary)
            UserDefaults.standard.removeObject(forKey: name)
        }
        UserDefaults.standard.removeObject(forKey: "soundcloud_token_expiry")
        NSUbiquitousKeyValueStore.default.removeObject(forKey: "soundcloud_access_token")
    }

    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService,
         kSecAttrAccount as String: name]
    }

    private func readKeychain(_ name: String) -> Data? {
        var lookup = query(name)
        lookup[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &value) == errSecSuccess else { return nil }
        return value as? Data
    }

    private func store(_ tokens: Tokens) throws {
        let attributes: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(tokens),
                                        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let lookup = query("session")
        var status = SecItemUpdate(lookup as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(lookup.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    private func api(_ url: URL, method: String = "GET") async throws -> Data {
        guard url.scheme == "https", url.host == "api.soundcloud.com", url.port == nil,
              url.user == nil, url.password == nil else { throw SoundCloudError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.httpMethod = method
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Accept")
        let original = try await token()
        request.setValue("OAuth " + original, forHTTPHeaderField: "Authorization")
        var (data, response) = try await URLSession.shared.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 401 {
            let updated = try await token(forceRefresh: session?.access == original)
            request.setValue("OAuth " + updated, forHTTPHeaderField: "Authorization")
            (data, response) = try await URLSession.shared.data(for: request)
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw SoundCloudError.invalidResponse }
        guard (200..<300).contains(status) else { throw SoundCloudError.http(status) }
        return data
    }

    private struct Page<Item: Decodable>: Decodable {
        let collection: SoundCloudEntries<Item>
        let next_href: URL?
    }

    private func pages<Item: Decodable>(_ initial: URL, as type: Item.Type) async throws -> [Item] {
        var next: URL? = initial
        var visited = Set<URL>()
        var result: [Item] = []
        while let url = next {
            try Task.checkCancellation()
            guard visited.insert(url).inserted else { throw SoundCloudError.invalidResponse }
            let data = try await api(url)
            let decoder = JSONDecoder()
            if let array = try? decoder.decode(SoundCloudEntries<Item>.self, from: data) {
                result.append(contentsOf: array.items)
                return result
            }
            let page = try decoder.decode(Page<Item>.self, from: data)
            result.append(contentsOf: page.collection.items)
            next = page.next_href
        }
        return result
    }

    private func available(_ tracks: [SoundCloudTrack]) -> [SoundCloudTrack] {
        var seen = Set<Int>()
        return tracks.filter { $0.webURL != nil && $0.access != "blocked" && seen.insert($0.id).inserted }
    }

    func fetchLikes() async throws -> [SoundCloudTrack] {
        struct Like: Decodable {
            let track: SoundCloudTrack?
            init(from decoder: Decoder) throws {
                enum Keys: String, CodingKey { case track }
                let values = try decoder.container(keyedBy: Keys.self)
                track = values.contains(.track) ? try values.decodeIfPresent(SoundCloudTrack.self, forKey: .track)
                                                : try SoundCloudTrack(from: decoder)
            }
        }
        let url = URL(string: "https://api.soundcloud.com/me/likes/tracks?linked_partitioning=true&limit=200")!
        let tracks = try await pages(url, as: Like.self).compactMap(\.track)
        try Task.checkCancellation()
        likedIDs = Set(tracks.map(\.id))
        return available(tracks)
    }

    func fetchPlaylistTracks() async throws -> [SoundCloudTrack] {
        struct Playlist: Decodable {
            let urn: String
            init(from decoder: Decoder) throws {
                enum Keys: String, CodingKey { case urn, id }
                let entry = try decoder.container(keyedBy: Keys.self)
                if let value = try entry.decodeIfPresent(String.self, forKey: .urn) {
                    urn = value
                } else if let value = try? entry.decode(Int.self, forKey: .id) {
                    urn = "soundcloud:playlists:" + String(value)
                } else {
                    urn = "soundcloud:playlists:" + (try entry.decode(String.self, forKey: .id))
                }
            }
        }
        let list = URL(string: "https://api.soundcloud.com/me/playlists?show_tracks=false&linked_partitioning=true&limit=200")!
        var tracks = [SoundCloudTrack]()
        for playlist in try await pages(list, as: Playlist.self) {
            let urn = playlist.urn
            guard urn.hasPrefix("soundcloud:playlists:"), Int(urn.dropFirst("soundcloud:playlists:".count)) != nil else { continue }
            let url = URL(string: "https://api.soundcloud.com/playlists/" + urn + "/tracks?linked_partitioning=true&limit=200")!
            do {
                tracks.append(contentsOf: try await pages(url, as: SoundCloudTrack.self))
            } catch SoundCloudError.http(let status) where [403, 404, 410].contains(status) {
                continue
            }
        }
        return available(tracks)
    }

    func fetchPopularThisWeek() async throws -> [SoundCloudTrack] {
        let url = URL(string: "https://api.soundcloud.com/tracks?q=DJ%20mix&limit=100&access=playable&duration%5Bfrom%5D=3600000")!
        let data = try await api(url)
        let decoder = JSONDecoder()
        let firstPage: [SoundCloudTrack]
        if let array = try? decoder.decode(SoundCloudEntries<SoundCloudTrack>.self, from: data) {
            firstPage = array.items
        } else {
            firstPage = try decoder.decode(Page<SoundCloudTrack>.self, from: data).collection.items
        }
        return available(firstPage).sorted { ($0.playbackCount ?? 0) > ($1.playbackCount ?? 0) }
    }

    func likeTrack(_ id: Int) async throws {
        _ = try await api(URL(string: "https://api.soundcloud.com/likes/tracks/soundcloud:tracks:" + String(id))!, method: "POST")
        likedIDs.insert(id)
    }

    func unlikeTrack(_ id: Int) async throws {
        _ = try await api(URL(string: "https://api.soundcloud.com/likes/tracks/soundcloud:tracks:" + String(id))!, method: "DELETE")
        likedIDs.remove(id)
    }

    func isTrackLiked(_ id: Int) async -> Bool {
        if likedIDs.contains(id) { return true }
        guard isAuthenticated,
              let data = try? await api(URL(string: "https://api.soundcloud.com/tracks/soundcloud:tracks:" + String(id))!),
              let track = try? JSONDecoder().decode(SoundCloudTrack.self, from: data) else { return false }
        return track.userFavorite == true
    }


}

enum SoundCloudError: LocalizedError {
    case authFailed, invalidResponse, http(Int)
    var errorDescription: String? {
        switch self {
        case .authFailed: return "SoundCloud sign-in has expired or the server could not complete it. Reconnect your account."
        case .invalidResponse: return "SoundCloud returned an unreadable response."
        case .http(429): return "SoundCloud has reached its request limit. Try again later."
        case .http(let status): return "SoundCloud returned an error (HTTP " + String(status) + ")."
        }
    }
}
