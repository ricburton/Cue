//
//  ScrubberThumbnailCache.swift
//  Cue
//
//  Disk-based thumbnail cache for custom scrubber
//

import Foundation
import UIKit
import Photos
import AVFoundation

actor ScrubberThumbnailCache {
    static let shared = ScrubberThumbnailCache()

    private let cacheDirectory: URL
    private let fileManager = FileManager.default
    private var generationTasks: [String: Task<Void, Never>] = [:]

    private init() {
        // Create cache directory in app's caches directory (better for thumbnails)
        let cachesPath = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cacheDirectory = cachesPath.appendingPathComponent("ScrubberThumbnails", isDirectory: true)

        // Create directory if it doesn't exist
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    /// Get the cached thumbnail path for a video asset
    private func thumbnailPath(for assetIdentifier: String) -> URL {
        return cacheDirectory.appendingPathComponent("\(assetIdentifier).jpg")
    }

    /// Check if a thumbnail exists for the asset
    func hasThumbnail(for assetIdentifier: String) -> Bool {
        let path = thumbnailPath(for: assetIdentifier)
        return fileManager.fileExists(atPath: path.path)
    }

    /// Load thumbnail from disk cache (synchronous for fast access)
    nonisolated func loadThumbnail(for assetIdentifier: String) -> UIImage? {
        let cachesPath = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let cacheDir = cachesPath.appendingPathComponent("ScrubberThumbnails", isDirectory: true)
        let path = cacheDir.appendingPathComponent("\(assetIdentifier).jpg")

        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        return UIImage(contentsOfFile: path.path)
    }

    /// Generate and cache a thumbnail for the given asset
    func generateThumbnail(for assetIdentifier: String) async {
        // Check if already generating
        if generationTasks[assetIdentifier] != nil {
            return
        }

        // Check if already cached
        if hasThumbnail(for: assetIdentifier) {
            return
        }

        let task = Task {
            await performGeneration(for: assetIdentifier)
        }

        generationTasks[assetIdentifier] = task
        await task.value
        generationTasks.removeValue(forKey: assetIdentifier)
    }

    private func performGeneration(for assetIdentifier: String) async {
        // Fetch the PHAsset
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else {
            print("⚠️ ScrubberCache: Failed to fetch asset for identifier: \(assetIdentifier)")
            return
        }

        // Generate thumbnail using PHImageManager
        let thumbnail = await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            let options = PHImageRequestOptions()
            options.isSynchronous = false
            options.deliveryMode = .highQualityFormat  // High quality for cached thumbnails
            options.isNetworkAccessAllowed = true  // Allow network for iCloud videos
            options.resizeMode = .exact

            // Request higher resolution thumbnail for better quality (300x300 for retina displays)
            // This is 2x the display size for crisp rendering on high-DPI screens
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 300, height: 300),
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                // Check for errors
                if let info = info {
                    if let error = info[PHImageErrorKey] as? Error {
                        print("⚠️ ScrubberCache: PHImageManager error: \(error.localizedDescription)")
                        continuation.resume(returning: nil)
                        return
                    }
                    if let cancelled = info[PHImageCancelledKey] as? Bool, cancelled {
                        continuation.resume(returning: nil)
                        return
                    }
                    // Wait for non-degraded image
                    if let degraded = info[PHImageResultIsDegradedKey] as? Bool, degraded {
                        return  // Wait for better quality
                    }
                }

                continuation.resume(returning: image)
            }
        }

        guard let thumbnail = thumbnail else {
            print("⚠️ ScrubberCache: Failed to generate thumbnail for asset: \(assetIdentifier)")
            return
        }

        // Save to disk as high-quality JPEG (better quality/size ratio than PNG)
        let path = thumbnailPath(for: assetIdentifier)
        if let jpegData = thumbnail.jpegData(compressionQuality: 0.92) {
            do {
                try jpegData.write(to: path)
                print("✅ ScrubberCache: Saved thumbnail for asset: \(asset.value(forKey: "filename") as? String ?? assetIdentifier)")
            } catch {
                print("⚠️ ScrubberCache: Failed to write thumbnail: \(error.localizedDescription)")
            }
        }
    }

    /// Pre-generate thumbnails for multiple videos
    func preGenerateThumbnails(for assetIdentifiers: [String]) async {
        print("📸 ScrubberCache: Pre-generating thumbnails for \(assetIdentifiers.count) videos...")

        for identifier in assetIdentifiers {
            await generateThumbnail(for: identifier)
            // Small delay to avoid overwhelming the system
            try? await Task.sleep(nanoseconds: 100_000_000) // 0.1 seconds
        }

        print("✅ ScrubberCache: Pre-generation complete")
    }

    /// Delete cached thumbnail for an asset
    func deleteThumbnail(for assetIdentifier: String) {
        let path = thumbnailPath(for: assetIdentifier)
        try? fileManager.removeItem(at: path)
    }

    /// Clear all cached thumbnails
    func clearCache() {
        try? fileManager.removeItem(at: cacheDirectory)
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        print("🗑️ ScrubberCache: Cleared all thumbnails")
    }

    /// Get cache size in bytes
    func getCacheSize() -> Int64 {
        guard let files = try? fileManager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }

        var totalSize: Int64 = 0
        for file in files {
            if let fileSize = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                totalSize += Int64(fileSize)
            }
        }

        return totalSize
    }
}
