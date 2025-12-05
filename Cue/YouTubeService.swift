//
//  YouTubeService.swift
//  Cue
//
//  YouTube Data API v3 integration for searching mixes
//

import Foundation
import Combine

class YouTubeService: ObservableObject {
    static let shared = YouTubeService()

    @Published var isLoading = false
    @Published var videos: [YouTubeMixCategory: [YouTubeVideo]] = [:]
    @Published var errorMessage: String?

    private let baseURL = "https://www.googleapis.com/youtube/v3"
    private let minimumDurationSeconds: TimeInterval = 3600 // 1 hour minimum

    private var apiKey: String? {
        SecretsManager.shared.youTubeAPIKey
    }

    private var cachedVideos: [String: (videos: [YouTubeVideo], timestamp: Date)] = [:]
    private let cacheExpirationSeconds: TimeInterval = 3600 // Cache for 1 hour

    // Disk cache for persistence across app restarts
    private let cacheDirectory: URL
    private let cacheFile: URL
    private static let diskCacheVersion = 1

    /// Structure for disk cache serialization
    private struct DiskCacheEntry: Codable {
        let videos: [YouTubeVideo]
        let timestamp: Date
    }

    private struct DiskCache: Codable {
        let version: Int
        let entries: [String: DiskCacheEntry]
    }

    private init() {
        // Setup cache directory
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        cacheDirectory = documentsPath.appendingPathComponent("YouTubeCache", isDirectory: true)
        cacheFile = cacheDirectory.appendingPathComponent("categories.json")

        // Create directory if needed
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        // Load cache from disk
        loadCacheFromDisk()

        print("📺 YouTubeService: Initialized with disk cache at \(cacheDirectory.path)")
    }

    // MARK: - Public API

    func fetchVideos(for category: YouTubeMixCategory, forceRefresh: Bool = false) async throws -> [YouTubeVideo] {
        // Check cache first
        let cacheKey = category.rawValue
        if !forceRefresh,
           let cached = cachedVideos[cacheKey],
           Date().timeIntervalSince(cached.timestamp) < cacheExpirationSeconds {
            print("YouTube: Using cached videos for \(category.rawValue)")
            return cached.videos
        }

        guard let apiKey = apiKey else {
            throw YouTubeError.missingAPIKey
        }

        print("YouTube: Searching for \(category.rawValue) mixes...")

        // Step 1: Search for videos (with optional date filter)
        let searchResults = try await searchVideos(
            query: category.searchQuery,
            apiKey: apiKey,
            publishedAfter: category.publishedAfterDate
        )

        guard !searchResults.isEmpty else {
            print("YouTube: No search results for \(category.rawValue)")
            return []
        }

        // Step 2: Get video details (duration, view count)
        let videoIds = searchResults.compactMap { $0.id.videoId }
        let videoDetails = try await fetchVideoDetails(ids: videoIds, apiKey: apiKey)

        // Step 3: Combine and filter by duration (>= 1 hour) and view count (if applicable)
        var videos: [YouTubeVideo] = []
        let minViewCount = category.minimumViewCount

        for searchItem in searchResults {
            guard let videoId = searchItem.id.videoId,
                  let detail = videoDetails.first(where: { $0.id == videoId }),
                  let contentDetails = detail.contentDetails else {
                continue
            }

            let duration = contentDetails.duration.parseISO8601Duration()
            let viewCount = Int(detail.statistics?.viewCount ?? "0") ?? 0

            // Skip videos shorter than 1 hour
            guard duration >= minimumDurationSeconds else {
                print("YouTube: Skipping '\(searchItem.snippet.title)' - only \(Int(duration/60))m")
                continue
            }

            // Skip videos below minimum view count (if category has one)
            if let minViews = minViewCount, viewCount < minViews {
                print("YouTube: Skipping '\(searchItem.snippet.title)' - only \(viewCount) views (need \(minViews)+)")
                continue
            }

            let video = YouTubeVideo(
                id: videoId,
                title: searchItem.snippet.title.decodingHTMLEntities(),
                channelTitle: searchItem.snippet.channelTitle.decodingHTMLEntities(),
                description: searchItem.snippet.description.decodingHTMLEntities(),
                thumbnailURL: searchItem.snippet.thumbnails?.medium?.url,
                highResThumbnailURL: searchItem.snippet.thumbnails?.high?.url ?? searchItem.snippet.thumbnails?.maxres?.url,
                duration: duration,
                publishedAt: parseDate(searchItem.snippet.publishedAt),
                viewCount: viewCount,
                category: category
            )

            videos.append(video)
        }

        // Sort by view count (most popular first)
        videos.sort { ($0.viewCount ?? 0) > ($1.viewCount ?? 0) }

        print("YouTube: Found \(videos.count) videos over 1 hour for \(category.rawValue)\(minViewCount != nil ? " with 100k+ views" : "")")

        // Cache results in memory and persist to disk
        cachedVideos[cacheKey] = (videos: videos, timestamp: Date())
        saveCacheToDisk()

        return videos
    }

    func fetchAllCategories(forceRefresh: Bool = false) async {
        await MainActor.run {
            isLoading = true
            errorMessage = nil
        }

        // Check API key first
        guard let key = apiKey, !key.isEmpty else {
            print("YouTube: No API key found in Secrets.plist")
            await MainActor.run {
                self.isLoading = false
                self.errorMessage = "YouTube API key missing. Add YouTubeAPIKey to Secrets.plist"
            }
            return
        }

        // Validate key format (should start with AIza)
        if !key.hasPrefix("AIza") {
            print("YouTube: Invalid API key format: \(key.prefix(20))...")
            await MainActor.run {
                self.isLoading = false
                self.errorMessage = "Invalid API key format. Need a YouTube Data API key (starts with AIza...)"
            }
            return
        }

        print("YouTube: Using API key: \(key.prefix(10))...")

        var allVideos: [YouTubeMixCategory: [YouTubeVideo]] = [:]
        var lastError: Error?

        for category in YouTubeMixCategory.allCases {
            do {
                let categoryVideos = try await fetchVideos(for: category, forceRefresh: forceRefresh)
                allVideos[category] = categoryVideos
            } catch {
                print("YouTube: Error fetching \(category.rawValue): \(error)")
                lastError = error
            }
        }

        await MainActor.run {
            self.videos = allVideos
            self.isLoading = false
            if allVideos.values.allSatisfy({ $0.isEmpty }) {
                if let ytError = lastError as? YouTubeError {
                    self.errorMessage = ytError.errorDescription
                } else {
                    self.errorMessage = "Failed to load mixes: \(lastError?.localizedDescription ?? "Unknown error")"
                }
            }
        }
    }

    /// Search for long-form mixes with a custom query (e.g., artist name)
    func searchCustomQuery(_ query: String) async throws -> [YouTubeVideo] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        guard let apiKey = apiKey else {
            throw YouTubeError.missingAPIKey
        }

        // Append "DJ set mix" to help find long-form content
        let enhancedQuery = "\(query) DJ set mix full"
        print("YouTube: Custom search for '\(enhancedQuery)'")

        // Search without date filter, no minimum view count
        let searchResults = try await searchVideos(
            query: enhancedQuery,
            apiKey: apiKey,
            publishedAfter: nil
        )

        guard !searchResults.isEmpty else {
            print("YouTube: No search results for '\(query)'")
            return []
        }

        // Get video details
        let videoIds = searchResults.compactMap { $0.id.videoId }
        let videoDetails = try await fetchVideoDetails(ids: videoIds, apiKey: apiKey)

        // Filter by duration only (1hr+), no view count filter
        var videos: [YouTubeVideo] = []

        for searchItem in searchResults {
            guard let videoId = searchItem.id.videoId,
                  let detail = videoDetails.first(where: { $0.id == videoId }),
                  let contentDetails = detail.contentDetails else {
                continue
            }

            let duration = contentDetails.duration.parseISO8601Duration()
            let viewCount = Int(detail.statistics?.viewCount ?? "0") ?? 0

            // Only filter by duration for custom search
            guard duration >= minimumDurationSeconds else {
                continue
            }

            let video = YouTubeVideo(
                id: videoId,
                title: searchItem.snippet.title.decodingHTMLEntities(),
                channelTitle: searchItem.snippet.channelTitle.decodingHTMLEntities(),
                description: searchItem.snippet.description.decodingHTMLEntities(),
                thumbnailURL: searchItem.snippet.thumbnails?.medium?.url,
                highResThumbnailURL: searchItem.snippet.thumbnails?.high?.url ?? searchItem.snippet.thumbnails?.maxres?.url,
                duration: duration,
                publishedAt: parseDate(searchItem.snippet.publishedAt),
                viewCount: viewCount,
                category: nil
            )

            videos.append(video)
        }

        // Sort by view count
        videos.sort { ($0.viewCount ?? 0) > ($1.viewCount ?? 0) }

        print("YouTube: Found \(videos.count) videos over 1 hour for '\(query)'")
        return videos
    }

    // MARK: - Private API Calls

    private func searchVideos(query: String, apiKey: String, publishedAfter: Date? = nil) async throws -> [YouTubeSearchItem] {
        guard var components = URLComponents(string: "\(baseURL)/search") else {
            throw YouTubeError.invalidURL
        }

        var queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "videoDuration", value: "long"), // Videos > 20 minutes
            URLQueryItem(name: "videoEmbeddable", value: "true"), // Only embeddable videos
            URLQueryItem(name: "videoSyndicated", value: "true"), // Can be played outside youtube.com
            URLQueryItem(name: "maxResults", value: "50"), // Get more to have options after filtering
            URLQueryItem(name: "order", value: "viewCount"),
            URLQueryItem(name: "key", value: apiKey)
        ]

        // Add date filter if provided (for time-based popularity)
        if let publishedAfter = publishedAfter {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            let dateString = formatter.string(from: publishedAfter)
            queryItems.append(URLQueryItem(name: "publishedAfter", value: dateString))
            print("YouTube: Filtering to videos published after \(dateString)")
        }

        components.queryItems = queryItems

        guard let url = components.url else {
            throw YouTubeError.invalidURL
        }

        print("YouTube: Searching: \(url)")

        var request = URLRequest(url: url)
        request.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: request)

        if let httpResponse = response as? HTTPURLResponse {
            print("YouTube: Search response status: \(httpResponse.statusCode)")

            if httpResponse.statusCode == 403 {
                if let responseStr = String(data: data, encoding: .utf8) {
                    print("YouTube: 403 Error: \(responseStr)")
                }
                throw YouTubeError.quotaExceeded
            }

            if httpResponse.statusCode != 200 {
                if let responseStr = String(data: data, encoding: .utf8) {
                    print("YouTube: Error response: \(responseStr)")
                }
                throw YouTubeError.apiError(httpResponse.statusCode)
            }
        }

        let searchResponse = try JSONDecoder().decode(YouTubeSearchResponse.self, from: data)
        return searchResponse.items
    }

    private func fetchVideoDetails(ids: [String], apiKey: String) async throws -> [YouTubeVideoDetail] {
        guard !ids.isEmpty else { return [] }

        guard var components = URLComponents(string: "\(baseURL)/videos") else {
            throw YouTubeError.invalidURL
        }

        components.queryItems = [
            URLQueryItem(name: "part", value: "contentDetails,statistics"),
            URLQueryItem(name: "id", value: ids.joined(separator: ",")),
            URLQueryItem(name: "key", value: apiKey)
        ]

        guard let url = components.url else {
            throw YouTubeError.invalidURL
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 30

        let (data, response) = try await URLSession.shared.data(for: request)

        if let httpResponse = response as? HTTPURLResponse {
            print("YouTube: Details response status: \(httpResponse.statusCode)")

            if httpResponse.statusCode != 200 {
                throw YouTubeError.apiError(httpResponse.statusCode)
            }
        }

        let detailsResponse = try JSONDecoder().decode(YouTubeVideoDetailsResponse.self, from: data)
        return detailsResponse.items
    }

    private func parseDate(_ dateString: String?) -> Date? {
        guard let dateString = dateString else { return nil }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        if let date = formatter.date(from: dateString) {
            return date
        }

        // Try without fractional seconds
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: dateString)
    }

    // MARK: - Disk Cache

    /// Load cached videos from disk into memory
    private func loadCacheFromDisk() {
        guard FileManager.default.fileExists(atPath: cacheFile.path) else {
            print("📺 YouTubeService: No disk cache found")
            return
        }

        do {
            let data = try Data(contentsOf: cacheFile)
            let diskCache = try JSONDecoder().decode(DiskCache.self, from: data)

            // Check version - clear if outdated
            if diskCache.version < YouTubeService.diskCacheVersion {
                print("📺 YouTubeService: Clearing outdated disk cache (v\(diskCache.version) -> v\(YouTubeService.diskCacheVersion))")
                clearDiskCache()
                return
            }

            // Load entries into memory cache
            var loadedCount = 0
            for (key, entry) in diskCache.entries {
                cachedVideos[key] = (videos: entry.videos, timestamp: entry.timestamp)
                loadedCount += entry.videos.count
            }

            print("📺 YouTubeService: Loaded \(diskCache.entries.count) categories (\(loadedCount) videos) from disk cache")
        } catch {
            print("📺 YouTubeService: Failed to load disk cache: \(error)")
            clearDiskCache()
        }
    }

    /// Save current memory cache to disk
    private func saveCacheToDisk() {
        var entries: [String: DiskCacheEntry] = [:]

        for (key, value) in cachedVideos {
            entries[key] = DiskCacheEntry(videos: value.videos, timestamp: value.timestamp)
        }

        let diskCache = DiskCache(version: YouTubeService.diskCacheVersion, entries: entries)

        do {
            let data = try JSONEncoder().encode(diskCache)
            try data.write(to: cacheFile)
            print("📺 YouTubeService: Saved \(entries.count) categories to disk cache")
        } catch {
            print("📺 YouTubeService: Failed to save disk cache: \(error)")
        }
    }

    /// Clear the disk cache
    func clearDiskCache() {
        try? FileManager.default.removeItem(at: cacheFile)
        cachedVideos.removeAll()
        print("📺 YouTubeService: Disk cache cleared")
    }

    /// Check if cache has valid (non-expired) data for immediate display
    func hasCachedData() -> Bool {
        return !cachedVideos.isEmpty
    }

    /// Get cached videos without network fetch (for immediate display)
    func getCachedVideos() -> [YouTubeMixCategory: [YouTubeVideo]] {
        var result: [YouTubeMixCategory: [YouTubeVideo]] = [:]
        for category in YouTubeMixCategory.allCases {
            if let cached = cachedVideos[category.rawValue] {
                result[category] = cached.videos
            }
        }
        return result
    }

    /// Check if the cache is still valid (not expired)
    func isCacheValid() -> Bool {
        guard !cachedVideos.isEmpty else { return false }

        // Check if any category has valid (non-expired) cache
        for (_, value) in cachedVideos {
            if Date().timeIntervalSince(value.timestamp) < cacheExpirationSeconds {
                return true
            }
        }
        return false
    }
}

// MARK: - Errors

enum YouTubeError: Error, LocalizedError {
    case missingAPIKey
    case invalidURL
    case quotaExceeded
    case apiError(Int)
    case networkError

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "YouTube API key not found. Please add it to Secrets.plist"
        case .invalidURL:
            return "Invalid API URL"
        case .quotaExceeded:
            return "YouTube API quota exceeded. Try again later."
        case .apiError(let code):
            return "YouTube API error (code: \(code))"
        case .networkError:
            return "Network error. Please check your connection."
        }
    }
}
