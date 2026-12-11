//
//  YouTubeThumbnailCache.swift
//  Cue
//
//  Disk-based cache for YouTube video thumbnail images
//

import Foundation
import UIKit

/// Actor-based disk cache for YouTube thumbnail images
actor YouTubeThumbnailCache {
    static let shared = YouTubeThumbnailCache()

    private let cacheDirectory: URL
    private var inFlightTasks: [String: Task<UIImage?, Never>] = [:]

    private init() {
        let cachesPath = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cacheDirectory = cachesPath.appendingPathComponent("YouTubeThumbnails", isDirectory: true)

        // Create directory if needed
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        print("🎬 YouTubeThumbnails: Initialized at \(cacheDirectory.path)")
    }

    /// Get thumbnail from disk cache (returns nil if not cached)
    func getThumbnail(for videoId: String) -> UIImage? {
        let path = cacheDirectory.appendingPathComponent("\(videoId).jpg")

        guard FileManager.default.fileExists(atPath: path.path) else {
            return nil
        }

        return UIImage(contentsOfFile: path.path)
    }

    /// Check if thumbnail is cached for a video
    func hasThumbnail(for videoId: String) -> Bool {
        let path = cacheDirectory.appendingPathComponent("\(videoId).jpg")
        return FileManager.default.fileExists(atPath: path.path)
    }

    /// Save thumbnail image to disk cache
    func saveThumbnail(_ image: UIImage, for videoId: String) {
        let path = cacheDirectory.appendingPathComponent("\(videoId).jpg")

        // Save as JPEG with good quality
        guard let data = image.jpegData(compressionQuality: 0.85) else {
            print("❌ YouTubeThumbnails: Failed to encode image for video \(videoId)")
            return
        }

        do {
            try data.write(to: path)
            // Don't log every save - too noisy
        } catch {
            print("❌ YouTubeThumbnails: Failed to save image for video \(videoId): \(error)")
        }
    }

    /// Get or fetch thumbnail with request deduplication
    func getOrFetchThumbnail(for videoId: String, thumbnailURL: String?) async -> UIImage? {
        // Check disk cache first
        if let cached = getThumbnail(for: videoId) {
            return cached
        }

        // Need a URL to fetch
        guard let urlString = thumbnailURL, let url = URL(string: urlString) else {
            return nil
        }

        // Check if already fetching (deduplication)
        if let existingTask = inFlightTasks[videoId] {
            return await existingTask.value
        }

        // Create fetch task
        let task = Task<UIImage?, Never> {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                if let image = UIImage(data: data) {
                    // Cache the result
                    saveThumbnail(image, for: videoId)
                    return image
                }
            } catch {
                // Silent failure - thumbnails are non-critical
            }
            return nil
        }

        inFlightTasks[videoId] = task
        let result = await task.value
        inFlightTasks.removeValue(forKey: videoId)

        return result
    }

    /// Clear all cached thumbnails
    func clearCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        inFlightTasks.removeAll()
        print("🗑️ YouTubeThumbnails: Cache cleared")
    }

    /// Get total cache size in bytes
    func getCacheSize() -> Int64 {
        guard let files = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }

        var totalSize: Int64 = 0
        for file in files {
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                totalSize += Int64(size)
            }
        }
        return totalSize
    }
}
