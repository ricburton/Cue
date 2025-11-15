//
//  SoundCloudService.swift
//  Cue
//
//  SoundCloud API service with OAuth authentication
//

import Foundation
import UIKit

@MainActor
class SoundCloudService: ObservableObject {
    static let shared = SoundCloudService()

    // MARK: - Configuration
    // TODO: Replace these with your SoundCloud app credentials from https://soundcloud.com/you/apps
    private let clientID = "YOUR_CLIENT_ID_HERE"
    private let clientSecret = "YOUR_CLIENT_SECRET_HERE"
    private let redirectURI = "cue://soundcloud/callback"

    // MARK: - API Endpoints
    private let baseURL = "https://api.soundcloud.com"
    private let authURL = "https://soundcloud.com/connect"

    // MARK: - Authentication State
    @Published private(set) var isAuthenticated = false
    private var accessToken: String?
    private var refreshToken: String?

    // MARK: - Cache
    private var artworkCache: [Int: UIImage] = [:]
    private var currentFetchTask: Task<[SoundCloudTrack], Error>?

    private init() {
        // Load saved tokens
        loadTokens()
    }

    // MARK: - OAuth Flow

    func getAuthorizationURL() -> URL? {
        guard clientID != "YOUR_CLIENT_ID_HERE" else {
            print("❌ SoundCloud: Client ID not configured")
            return nil
        }

        var components = URLComponents(string: "\(authURL)")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "non-expiring")
        ]

        return components?.url
    }

    func handleCallback(url: URL) async -> Bool {
        print("🔐 SoundCloud: Handling OAuth callback")

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let code = components.queryItems?.first(where: { $0.name == "code" })?.value else {
            print("❌ SoundCloud: No authorization code in callback")
            return false
        }

        print("✅ SoundCloud: Got authorization code")

        // Exchange code for access token
        return await exchangeCodeForToken(code)
    }

    private func exchangeCodeForToken(_ code: String) async -> Bool {
        guard clientID != "YOUR_CLIENT_ID_HERE",
              clientSecret != "YOUR_CLIENT_SECRET_HERE" else {
            print("❌ SoundCloud: Client credentials not configured")
            return false
        }

        let tokenURL = URL(string: "\(baseURL)/oauth2/token")!

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let bodyParams = [
            "client_id": clientID,
            "client_secret": clientSecret,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI,
            "code": code
        ]

        request.httpBody = bodyParams
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }
            .joined(separator: "&")
            .data(using: .utf8)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                print("❌ SoundCloud: Invalid response type")
                return false
            }

            print("🔐 SoundCloud: Token exchange response status: \(httpResponse.statusCode)")

            guard httpResponse.statusCode == 200 else {
                if let responseString = String(data: data, encoding: .utf8) {
                    print("❌ SoundCloud: Token exchange failed: \(responseString)")
                }
                return false
            }

            let tokenResponse = try JSONDecoder().decode(TokenResponse.self, from: data)
            accessToken = tokenResponse.accessToken
            refreshToken = tokenResponse.refreshToken

            saveTokens()
            isAuthenticated = true

            print("✅ SoundCloud: Successfully authenticated")
            return true

        } catch {
            print("❌ SoundCloud: Token exchange error: \(error)")
            return false
        }
    }

    func logout() {
        accessToken = nil
        refreshToken = nil
        isAuthenticated = false
        artworkCache.removeAll()
        clearTokens()
        print("🔓 SoundCloud: Logged out")
    }

    // MARK: - API Calls

    func fetchAllTracks() async throws -> [SoundCloudTrack] {
        // Cancel any existing fetch
        currentFetchTask?.cancel()

        let task = Task<[SoundCloudTrack], Error> {
            guard isAuthenticated, let accessToken = accessToken else {
                throw SoundCloudError.notAuthenticated
            }

            print("📡 SoundCloud: Fetching liked tracks...")

            var allTracks: [SoundCloudTrack] = []
            var nextHref: String? = "\(baseURL)/me/favorites?limit=200"

            // Fetch all pages
            while let urlString = nextHref {
                if Task.isCancelled {
                    throw SoundCloudError.requestCancelled
                }

                guard let url = URL(string: urlString) else {
                    break
                }

                var request = URLRequest(url: url)
                request.setValue("OAuth \(accessToken)", forHTTPHeaderField: "Authorization")

                let (data, response) = try await URLSession.shared.data(for: request)

                guard let httpResponse = response as? HTTPURLResponse else {
                    throw SoundCloudError.invalidResponse
                }

                if httpResponse.statusCode == 401 {
                    // Token expired
                    await MainActor.run {
                        self.logout()
                    }
                    throw SoundCloudError.notAuthenticated
                }

                guard httpResponse.statusCode == 200 else {
                    throw SoundCloudError.networkError("HTTP \(httpResponse.statusCode)")
                }

                let pageResponse = try JSONDecoder().decode(PaginatedResponse.self, from: data)

                // Filter for tracks over 1 hour that are streamable
                let longTracks = pageResponse.collection.filter { track in
                    track.durationInSeconds >= 3600 && track.streamURL != nil
                }

                allTracks.append(contentsOf: longTracks)

                print("📡 SoundCloud: Fetched page with \(pageResponse.collection.count) tracks, \(longTracks.count) are 1hr+ and streamable")

                // Check for next page
                nextHref = pageResponse.nextHref
            }

            print("✅ SoundCloud: Total tracks fetched: \(allTracks.count)")
            return allTracks
        }

        currentFetchTask = task
        return try await task.value
    }

    func fetchArtwork(for track: SoundCloudTrack) async -> UIImage? {
        // Check cache first
        if let cached = artworkCache[track.id] {
            return cached
        }

        guard let artworkURL = track.artworkURL else {
            return nil
        }

        do {
            let (data, _) = try await URLSession.shared.data(from: artworkURL)
            if let image = UIImage(data: data) {
                artworkCache[track.id] = image
                return image
            }
        } catch {
            print("⚠️ SoundCloud: Failed to fetch artwork for track \(track.id): \(error)")
        }

        return nil
    }

    // MARK: - Token Persistence

    private func saveTokens() {
        UserDefaults.standard.set(accessToken, forKey: "soundcloud_access_token")
        UserDefaults.standard.set(refreshToken, forKey: "soundcloud_refresh_token")
    }

    private func loadTokens() {
        accessToken = UserDefaults.standard.string(forKey: "soundcloud_access_token")
        refreshToken = UserDefaults.standard.string(forKey: "soundcloud_refresh_token")
        isAuthenticated = accessToken != nil
    }

    private func clearTokens() {
        UserDefaults.standard.removeObject(forKey: "soundcloud_access_token")
        UserDefaults.standard.removeObject(forKey: "soundcloud_refresh_token")
    }
}

// MARK: - Response Models

private struct TokenResponse: Codable {
    let accessToken: String
    let refreshToken: String?
    let scope: String?
    let expiresIn: Int?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case scope
        case expiresIn = "expires_in"
    }
}

private struct PaginatedResponse: Codable {
    let collection: [SoundCloudTrack]
    let nextHref: String?

    enum CodingKeys: String, CodingKey {
        case collection
        case nextHref = "next_href"
    }
}
