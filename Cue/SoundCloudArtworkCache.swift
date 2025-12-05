//
//  SoundCloudArtworkCache.swift
//  Cue
//
//  Disk-based cache for SoundCloud track artwork images
//

import Foundation
import UIKit

/// Actor-based disk cache for SoundCloud artwork images
actor SoundCloudArtworkCache {
    static let shared = SoundCloudArtworkCache()

    private let cacheDirectory: URL
    private var inFlightTasks: [Int: Task<UIImage?, Never>] = [:]

    private init() {
        let cachesPath = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cacheDirectory = cachesPath.appendingPathComponent("SoundCloudArtwork", isDirectory: true)

        // Create directory if needed
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        print("🎨 SoundCloudArtwork: Initialized at \(cacheDirectory.path)")
    }

    /// Get artwork from disk cache (returns nil if not cached)
    func getArtwork(for trackId: Int) -> UIImage? {
        let path = cacheDirectory.appendingPathComponent("\(trackId).jpg")

        guard FileManager.default.fileExists(atPath: path.path) else {
            return nil
        }

        return UIImage(contentsOfFile: path.path)
    }

    /// Check if artwork is cached for a track
    func hasArtwork(for trackId: Int) -> Bool {
        let path = cacheDirectory.appendingPathComponent("\(trackId).jpg")
        return FileManager.default.fileExists(atPath: path.path)
    }

    /// Save artwork image to disk cache
    func saveArtwork(_ image: UIImage, for trackId: Int) {
        let path = cacheDirectory.appendingPathComponent("\(trackId).jpg")

        // Save as JPEG with good quality
        guard let data = image.jpegData(compressionQuality: 0.85) else {
            print("❌ SoundCloudArtwork: Failed to encode image for track \(trackId)")
            return
        }

        do {
            try data.write(to: path)
            // Don't log every save - too noisy
        } catch {
            print("❌ SoundCloudArtwork: Failed to save image for track \(trackId): \(error)")
        }
    }

    /// Get or fetch artwork (with request deduplication)
    func getOrFetchArtwork(for trackId: Int, artworkURL: String?, fetchFunction: @escaping () async -> UIImage?) async -> UIImage? {
        // Check disk cache first
        if let cached = getArtwork(for: trackId) {
            return cached
        }

        // Check if already fetching (deduplication)
        if let existingTask = inFlightTasks[trackId] {
            return await existingTask.value
        }

        // Create fetch task
        let task = Task<UIImage?, Never> {
            let image = await fetchFunction()

            // Cache the result if successful
            if let image = image {
                await self.saveArtwork(image, for: trackId)
            }

            return image
        }

        inFlightTasks[trackId] = task
        let result = await task.value
        inFlightTasks.removeValue(forKey: trackId)

        return result
    }

    /// Preload artwork for multiple tracks (non-blocking)
    func preloadArtwork(for tracks: [(id: Int, artworkURL: String?)], using fetchFunction: @escaping (Int, String?) async -> UIImage?) {
        Task {
            for (trackId, artworkURL) in tracks {
                // Skip if already cached
                if hasArtwork(for: trackId) {
                    continue
                }

                // Fetch and cache
                if let image = await fetchFunction(trackId, artworkURL) {
                    saveArtwork(image, for: trackId)
                }

                // Small delay to avoid overwhelming network
                try? await Task.sleep(nanoseconds: 50_000_000) // 50ms
            }
        }
    }

    /// Clear all cached artwork
    func clearCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        inFlightTasks.removeAll()
        print("🗑️ SoundCloudArtwork: Cache cleared")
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
