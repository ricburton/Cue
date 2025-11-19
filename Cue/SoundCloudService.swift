//
//  SoundCloudService.swift
//  Cue
//
//  SoundCloud API integration and OAuth
//

import Foundation
import Combine
import UIKit

class SoundCloudService: ObservableObject {
    static let shared = SoundCloudService()

    private let clientID = "eghdP7g2b4pUId22Cv1St5Z51WVpEe5C"
    private let clientSecret = "q2uKoP01teOpxTNqHtwgGtdogDqJMa9H"
    private let redirectURI = "cue://soundcloud/callback"
    private let googleAPIKey = "AIzaSyDE9W-NPnOdlnRq4ZzFTOwOmzrBs1WL-fQ"
    private let googleSearchEngineID = "c1e1166bf148d4301"
    
    @Published var isAuthenticated = false
    @Published var accessToken: String?
    
    private let tokenKey = "soundcloud_access_token"
    
    private init() {
        loadAccessToken()
    }
    
    // MARK: - Authentication
    
    func getAuthorizationURL() -> URL? {
        var components = URLComponents(string: "https://soundcloud.com/connect")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "non-expiring")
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

        guard let url = URL(string: "https://api.soundcloud.com/oauth2/token") else {
            print("❌ SoundCloud: Invalid token exchange URL")
            return false
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30

        let parameters = [
            "client_id": clientID,
            "client_secret": clientSecret,
            "redirect_uri": redirectURI,
            "grant_type": "authorization_code",
            "code": code
        ]

        let bodyString = parameters.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        request.httpBody = bodyString.data(using: .utf8)

        print("🔐 SoundCloud: Token exchange request to: \(url)")
        print("🔐 SoundCloud: Request body: \(bodyString)")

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

                if let token = json["access_token"] as? String {
                    print("✅ SoundCloud: Successfully got access token")
                    await MainActor.run {
                        self.accessToken = token
                        self.isAuthenticated = true
                        self.saveAccessToken(token)
                        print("✅ SoundCloud: Token saved and authenticated")
                    }
                    return true
                } else {
                    print("❌ SoundCloud: No access_token in response")
                    if let error = json["error"] as? String {
                        print("❌ SoundCloud: Error in response: \(error)")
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
    
    func logout() {
        accessToken = nil
        isAuthenticated = false
        UserDefaults.standard.removeObject(forKey: tokenKey)
    }
    
    private func saveAccessToken(_ token: String) {
        UserDefaults.standard.set(token, forKey: tokenKey)
    }
    
    private func loadAccessToken() {
        if let token = UserDefaults.standard.string(forKey: tokenKey) {
            accessToken = token
            isAuthenticated = true
        }
    }
    
    // MARK: - API Calls

    func fetchAllTracks() async throws -> [SoundCloudTrack] {
        print("🎵 SoundCloud: Fetching tracks from likes and playlists...")

        // Fetch likes and playlists independently - don't fail if one fails
        var likes: [SoundCloudTrack] = []
        var playlists: [SoundCloudTrack] = []

        // Try to fetch likes
        do {
            likes = try await fetchLikes()
            print("✅ SoundCloud: Successfully fetched \(likes.count) liked tracks")
        } catch {
            print("⚠️ SoundCloud: Failed to fetch likes: \(error.localizedDescription)")
            // Continue with empty likes array
        }

        // Try to fetch playlist tracks
        do {
            playlists = try await fetchPlaylistTracks()
            print("✅ SoundCloud: Successfully fetched \(playlists.count) playlist tracks")
        } catch {
            print("⚠️ SoundCloud: Failed to fetch playlists: \(error.localizedDescription)")
            // Continue with empty playlists array
        }

        // If both failed, throw error
        if likes.isEmpty && playlists.isEmpty {
            print("❌ SoundCloud: Both likes and playlists failed to load")
            throw SoundCloudError.networkError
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
        guard let token = accessToken else {
            print("❌ SoundCloud: Not authenticated - no access token")
            throw SoundCloudError.notAuthenticated
        }

        print("🔑 SoundCloud: Using token: \(String(token.prefix(10)))...")
        print("🔑 SoundCloud: Token length: \(token.count)")

        guard var components = URLComponents(string: "https://api.soundcloud.com/me/likes/tracks") else {
            print("❌ SoundCloud: Invalid URL")
            throw SoundCloudError.invalidURL
        }

        // Filter for playable tracks only and request more tracks
        components.queryItems = [
            URLQueryItem(name: "limit", value: "200"), // Get more tracks since we're filtering
            URLQueryItem(name: "access", value: "playable") // Only get streamable tracks
        ]

        guard let url = components.url else {
            print("❌ SoundCloud: Failed to build URL")
            throw SoundCloudError.invalidURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 60 // Increased from 30 to 60 seconds
        // Use Authorization header with OAuth prefix (required by SoundCloud API)
        request.setValue("OAuth \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        print("🔍 SoundCloud: Fetching likes from \(url)")
        print("🔍 SoundCloud: Request headers: \(request.allHTTPHeaderFields ?? [:])")
        print("🔍 SoundCloud: Using Authorization header with 60s timeout")

        var responseData: Data?
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            responseData = data

            // Debug response
            if let httpResponse = response as? HTTPURLResponse {
                print("📡 SoundCloud: Response status code: \(httpResponse.statusCode)")
                print("📡 SoundCloud: Response headers: \(httpResponse.allHeaderFields)")

                if let responseString = String(data: data, encoding: .utf8) {
                    print("📡 SoundCloud: Response body (first 500 chars): \(String(responseString.prefix(500)))")
                }

                if httpResponse.statusCode == 401 {
                    print("❌ SoundCloud: Unauthorized - token may be expired")
                    if let responseString = String(data: data, encoding: .utf8) {
                        print("❌ SoundCloud: Error response: \(responseString)")
                    }
                    // Don't auto-logout - let the user manually re-authenticate
                    // Auto-logout was causing users to lose their session unexpectedly
                    throw SoundCloudError.notAuthenticated
                } else if httpResponse.statusCode != 200 {
                    if let responseString = String(data: data, encoding: .utf8) {
                        print("❌ SoundCloud: Error response: \(responseString)")
                    }
                    throw SoundCloudError.networkError
                }
            }

            // Parse the response - it's an array of tracks directly
            let allLikedTracks = try JSONDecoder().decode([SoundCloudTrack].self, from: data)
            print("✅ SoundCloud: Fetched \(allLikedTracks.count) tracks directly from API")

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

        } catch let decodingError as DecodingError {
            print("❌ SoundCloud: Decoding error: \(decodingError)")

            // Detailed decoding error info
            switch decodingError {
            case .keyNotFound(let key, let context):
                print("❌ SoundCloud: Key '\(key.stringValue)' not found at: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))")
                print("❌ SoundCloud: Context: \(context.debugDescription)")
            case .typeMismatch(let type, let context):
                print("❌ SoundCloud: Type mismatch for \(type) at: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))")
                print("❌ SoundCloud: Context: \(context.debugDescription)")
            case .valueNotFound(let type, let context):
                print("❌ SoundCloud: Value of type \(type) not found at: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))")
            case .dataCorrupted(let context):
                print("❌ SoundCloud: Data corrupted at: \(context.codingPath.map { $0.stringValue }.joined(separator: "."))")
            @unknown default:
                print("❌ SoundCloud: Unknown decoding error")
            }

            // Also print first 1000 chars of response for debugging
            if let data = responseData, let responseString = String(data: data, encoding: .utf8) {
                print("📡 SoundCloud: Response preview: \(String(responseString.prefix(1000)))")
            }

            throw SoundCloudError.networkError
        } catch let urlError as URLError {
            print("❌ SoundCloud: URLError: \(urlError.localizedDescription)")
            print("❌ SoundCloud: URLError code: \(urlError.code)")

            // Specific error handling for common cases
            switch urlError.code {
            case .cancelled:
                print("⚠️ SoundCloud: Request was cancelled")
                throw SoundCloudError.requestCancelled
            case .timedOut:
                print("❌ SoundCloud: Request timed out")
                throw SoundCloudError.timeout
            case .notConnectedToInternet:
                print("❌ SoundCloud: No internet connection")
                throw SoundCloudError.noInternet
            default:
                throw SoundCloudError.networkError
            }
        } catch {
            print("❌ SoundCloud: Unexpected error: \(error)")
            throw SoundCloudError.networkError
        }
    }

    func fetchPlaylistTracks() async throws -> [SoundCloudTrack] {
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
                        print("❌ SoundCloud: Unauthorized for playlists (token may be expired)")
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