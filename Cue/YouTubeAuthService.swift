//
//  YouTubeAuthService.swift
//  Cue
//
//  YouTube OAuth and liked videos API
//

import Foundation
import Combine

class YouTubeAuthService: ObservableObject {
    static let shared = YouTubeAuthService()

    @Published var isAuthenticated = false
    @Published var isLoadingLikes = false
    @Published var likedMixes: [YouTubeVideo] = []
    @Published var errorMessage: String?

    private let tokenKey = "youtube_oauth_token"
    private let refreshTokenKey = "youtube_refresh_token"
    private let tokenExpiryKey = "youtube_token_expiry"

    private let baseURL = "https://www.googleapis.com/youtube/v3"
    private let authURL = "https://accounts.google.com/o/oauth2/v2/auth"
    private let tokenURL = "https://oauth2.googleapis.com/token"
    private let scope = "https://www.googleapis.com/auth/youtube.readonly"

    // Compute redirect URI from client ID (reversed client ID format for iOS)
    private var redirectURI: String {
        guard let clientID = clientID else { return "" }
        // Convert "XXX.apps.googleusercontent.com" to "com.googleusercontent.apps.XXX:/"
        let parts = clientID.components(separatedBy: ".")
        if parts.count >= 4 {
            // Reverse: apps.googleusercontent.com.XXX -> com.googleusercontent.apps.XXX
            let reversed = parts.reversed().joined(separator: ".")
            return "\(reversed):/"
        }
        return "com.googleusercontent.apps.\(clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")):/"
    }

    // URL scheme for ASWebAuthenticationSession callback (public for auth view)
    var callbackURLScheme: String {
        guard let clientID = clientID else { return "cue" }
        // The scheme is the reversed client ID without the path
        let parts = clientID.components(separatedBy: ".")
        if parts.count >= 4 {
            return parts.reversed().joined(separator: ".")
        }
        return "com.googleusercontent.apps.\(clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: ""))"
    }

    // Music-related keywords to filter for DJ sets and mixes
    private let musicKeywords = [
        "mix", "set", "dj", "live", "session", "performance",
        "techno", "house", "trance", "ambient", "electronic",
        "boiler room", "cercle", "burning man", "festival",
        "deep house", "melodic", "progressive", "minimal",
        "drum and bass", "dnb", "jungle", "breakbeat",
        "lofi", "lo-fi", "chill", "downtempo", "chillout"
    ]

    private var clientID: String? {
        SecretsManager.shared.youTubeOAuthClientID
    }

    var accessToken: String? {
        get { UserDefaults.standard.string(forKey: tokenKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: tokenKey)
            DispatchQueue.main.async {
                self.isAuthenticated = newValue != nil && !newValue!.isEmpty
            }
        }
    }

    private var refreshToken: String? {
        get { UserDefaults.standard.string(forKey: refreshTokenKey) }
        set { UserDefaults.standard.set(newValue, forKey: refreshTokenKey) }
    }

    private var tokenExpiry: Date? {
        get {
            let interval = UserDefaults.standard.double(forKey: tokenExpiryKey)
            return interval > 0 ? Date(timeIntervalSince1970: interval) : nil
        }
        set {
            UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: tokenExpiryKey)
        }
    }

    private init() {
        isAuthenticated = accessToken != nil && !accessToken!.isEmpty
        print("YouTube Auth: Initialized, authenticated: \(isAuthenticated)")
    }

    // MARK: - OAuth Flow

    func getAuthorizationURL() -> URL? {
        guard let clientID = clientID else {
            print("YouTube Auth: Missing OAuth Client ID in Secrets.plist")
            return nil
        }

        print("YouTube Auth: Client ID: \(clientID)")
        print("YouTube Auth: Redirect URI: \(redirectURI)")
        print("YouTube Auth: Callback scheme: \(callbackURLScheme)")

        var components = URLComponents(string: authURL)
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "access_type", value: "offline"), // Get refresh token
            URLQueryItem(name: "prompt", value: "consent") // Always show consent to get refresh token
        ]

        let url = components?.url
        print("YouTube Auth: Authorization URL: \(url?.absoluteString ?? "nil")")
        return url
    }

    func handleCallback(url: URL) async -> Bool {
        print("YouTube Auth: Handling callback: \(url.absoluteString)")

        // Parse the authorization code from callback
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value else {
            print("YouTube Auth: No authorization code in callback")
            return false
        }

        print("YouTube Auth: Got authorization code: \(code.prefix(20))...")

        // Exchange code for tokens
        return await exchangeCodeForTokens(code: code)
    }

    private func exchangeCodeForTokens(code: String) async -> Bool {
        guard let clientID = clientID else {
            print("YouTube Auth: Missing client ID")
            return false
        }

        guard let url = URL(string: tokenURL) else {
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let bodyParams = [
            "code": code,
            "client_id": clientID,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code"
        ]

        let bodyString = bodyParams.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")" }.joined(separator: "&")
        request.httpBody = bodyString.data(using: .utf8)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                print("YouTube Auth: Token exchange status: \(httpResponse.statusCode)")

                if httpResponse.statusCode != 200 {
                    if let errorStr = String(data: data, encoding: .utf8) {
                        print("YouTube Auth: Token error: \(errorStr)")
                    }
                    return false
                }
            }

            let tokenResponse = try JSONDecoder().decode(YouTubeTokenResponse.self, from: data)

            await MainActor.run {
                self.accessToken = tokenResponse.access_token
                self.refreshToken = tokenResponse.refresh_token
                if let expiresIn = tokenResponse.expires_in {
                    self.tokenExpiry = Date().addingTimeInterval(TimeInterval(expiresIn))
                }
                print("YouTube Auth: Token saved successfully")
            }

            return true
        } catch {
            print("YouTube Auth: Token exchange failed: \(error)")
            return false
        }
    }

    func refreshAccessToken() async -> Bool {
        guard let refreshToken = refreshToken, let clientID = clientID else {
            print("YouTube Auth: No refresh token or client ID")
            return false
        }

        guard let url = URL(string: tokenURL) else {
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let bodyParams = [
            "refresh_token": refreshToken,
            "client_id": clientID,
            "grant_type": "refresh_token"
        ]

        let bodyString = bodyParams.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")" }.joined(separator: "&")
        request.httpBody = bodyString.data(using: .utf8)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                let tokenResponse = try JSONDecoder().decode(YouTubeTokenResponse.self, from: data)

                await MainActor.run {
                    self.accessToken = tokenResponse.access_token
                    if let expiresIn = tokenResponse.expires_in {
                        self.tokenExpiry = Date().addingTimeInterval(TimeInterval(expiresIn))
                    }
                }

                print("YouTube Auth: Token refreshed successfully")
                return true
            }
        } catch {
            print("YouTube Auth: Token refresh failed: \(error)")
        }

        return false
    }

    func logout() {
        accessToken = nil
        refreshToken = nil
        tokenExpiry = nil
        likedMixes = []
        errorMessage = nil
        print("YouTube Auth: Logged out")
    }

    // MARK: - API Calls

    func fetchLikedMixes(forceRefresh: Bool = false) async {
        guard accessToken != nil else {
            await MainActor.run {
                self.errorMessage = "Not authenticated. Please connect your YouTube account."
            }
            return
        }

        // Check if token needs refresh
        if let expiry = tokenExpiry, expiry < Date() {
            print("YouTube Auth: Token expired, refreshing...")
            let refreshed = await refreshAccessToken()
            if !refreshed {
                await MainActor.run {
                    self.errorMessage = "Session expired. Please reconnect your account."
                    self.isAuthenticated = false
                }
                return
            }
        }

        await MainActor.run {
            self.isLoadingLikes = true
            self.errorMessage = nil
        }

        print("YouTube Likes: Fetching liked videos...")

        var allLikedVideos: [YouTubeVideo] = []
        var nextPageToken: String? = nil
        var pageCount = 0
        let maxPages = 10 // Limit to avoid excessive API calls

        do {
            repeat {
                let (videos, token) = try await fetchLikedVideosPage(
                    accessToken: accessToken!,
                    pageToken: nextPageToken
                )
                allLikedVideos.append(contentsOf: videos)
                nextPageToken = token
                pageCount += 1

                print("YouTube Likes: Page \(pageCount) - fetched \(videos.count) videos, total: \(allLikedVideos.count)")
            } while nextPageToken != nil && pageCount < maxPages

            // Filter for long music mixes
            let filteredMixes = filterForMusicMixes(allLikedVideos)

            await MainActor.run {
                self.likedMixes = filteredMixes
                self.isLoadingLikes = false
                print("YouTube Likes: Found \(filteredMixes.count) mixes from \(allLikedVideos.count) liked videos")
            }

        } catch {
            print("YouTube Likes: Error: \(error)")
            await MainActor.run {
                self.isLoadingLikes = false
                if let ytError = error as? YouTubeError {
                    self.errorMessage = ytError.errorDescription
                } else {
                    self.errorMessage = "Failed to load liked videos: \(error.localizedDescription)"
                }
            }
        }
    }

    private func fetchLikedVideosPage(accessToken: String, pageToken: String?) async throws -> ([YouTubeVideo], String?) {
        guard var components = URLComponents(string: "\(baseURL)/videos") else {
            throw YouTubeError.invalidURL
        }

        var queryItems = [
            URLQueryItem(name: "part", value: "snippet,contentDetails,statistics"),
            URLQueryItem(name: "myRating", value: "like"),
            URLQueryItem(name: "maxResults", value: "50")
        ]

        if let pageToken = pageToken {
            queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
        }

        components.queryItems = queryItems

        guard let url = components.url else {
            throw YouTubeError.invalidURL
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: request)

        if let httpResponse = response as? HTTPURLResponse {
            print("YouTube Likes: Response status: \(httpResponse.statusCode)")

            if httpResponse.statusCode == 401 {
                // Token expired, try refresh
                let refreshed = await refreshAccessToken()
                if refreshed, let newToken = self.accessToken {
                    return try await fetchLikedVideosPage(accessToken: newToken, pageToken: pageToken)
                }
                throw YouTubeError.apiError(401)
            }

            if httpResponse.statusCode == 403 {
                throw YouTubeError.quotaExceeded
            }

            if httpResponse.statusCode != 200 {
                throw YouTubeError.apiError(httpResponse.statusCode)
            }
        }

        let likedResponse = try JSONDecoder().decode(YouTubeLikedVideosResponse.self, from: data)

        let videos = likedResponse.items.compactMap { item -> YouTubeVideo? in
            guard let contentDetails = item.contentDetails else { return nil }

            let duration = contentDetails.duration.parseISO8601Duration()
            let viewCount = Int(item.statistics?.viewCount ?? "0") ?? 0

            return YouTubeVideo(
                id: item.id,
                title: item.snippet.title.decodingHTMLEntities(),
                channelTitle: item.snippet.channelTitle.decodingHTMLEntities(),
                description: item.snippet.description.decodingHTMLEntities(),
                thumbnailURL: item.snippet.thumbnails?.medium?.url,
                highResThumbnailURL: item.snippet.thumbnails?.high?.url ?? item.snippet.thumbnails?.maxres?.url,
                duration: duration,
                publishedAt: parseDate(item.snippet.publishedAt),
                viewCount: viewCount,
                category: nil
            )
        }

        return (videos, likedResponse.nextPageToken)
    }

    private func filterForMusicMixes(_ videos: [YouTubeVideo]) -> [YouTubeVideo] {
        let minimumDuration: TimeInterval = 3600 // 1 hour

        return videos.filter { video in
            // Must be at least 1 hour
            guard video.duration >= minimumDuration else {
                return false
            }

            // Check if title or description contains music-related keywords
            let titleLower = video.title.lowercased()
            let descLower = video.description.lowercased()

            let containsMusicKeyword = musicKeywords.contains { keyword in
                titleLower.contains(keyword) || descLower.contains(keyword)
            }

            // Also accept videos from known music channels
            let knownChannels = ["cercle", "boiler room", "mixmag", "resident advisor", "be-at.tv"]
            let isKnownChannel = knownChannels.contains { channel in
                video.channelTitle.lowercased().contains(channel)
            }

            return containsMusicKeyword || isKnownChannel
        }.sorted { ($0.viewCount ?? 0) > ($1.viewCount ?? 0) }
    }

    private func parseDate(_ dateString: String?) -> Date? {
        guard let dateString = dateString else { return nil }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        if let date = formatter.date(from: dateString) {
            return date
        }

        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: dateString)
    }
}

// MARK: - Response Models

struct YouTubeTokenResponse: Codable {
    let access_token: String
    let refresh_token: String?
    let expires_in: Int?
    let token_type: String?
    let scope: String?
}

struct YouTubeLikedVideosResponse: Codable {
    let items: [YouTubeLikedVideoItem]
    let nextPageToken: String?
    let pageInfo: YouTubePageInfo?
}

struct YouTubeLikedVideoItem: Codable {
    let id: String
    let snippet: YouTubeSnippet
    let contentDetails: YouTubeContentDetails?
    let statistics: YouTubeStatistics?
}
