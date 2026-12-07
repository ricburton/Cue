//
//  VideoThumbnailCache.swift
//  Cue
//
//  Created for thumbnail timeline feature
//

import Foundation
import AVFoundation
import UIKit
import Photos

actor VideoThumbnailCache {
    static let shared = VideoThumbnailCache()
    
    private var cache: [String: UIImage] = [:]
    private var generationTasks: [String: Task<UIImage?, Never>] = [:]
    
    private init() {}
    
    /// Generate a cache key for a video at a specific timestamp
    private func cacheKey(for source: VideoImageSource, at timestamp: TimeInterval) -> String {
        return source.cacheKey(at: timestamp)
    }
    
    /// Check if thumbnail is already cached (fast check)
    func getCachedThumbnail(for source: VideoImageSource, at timestamp: TimeInterval) async -> UIImage? {
        let key = cacheKey(for: source, at: timestamp)
        return cache[key]
    }

    /// Get preview timestamps for evenly-sized time segments.
    func getPreviewTimestamps(for duration: TimeInterval, interval: TimeInterval) -> [TimeInterval] {
        guard duration > 0 else { return [] }

        let safeInterval = max(interval, 1)
        let segmentCount = max(1, Int(ceil(duration / safeInterval)))

        return (0..<segmentCount).map { index in
            let startTime = Double(index) * safeInterval
            let endTime = min(startTime + safeInterval, duration)

            if endTime - startTime > 1 {
                return startTime + 1
            }

            return max(startTime, endTime - 0.1)
        }
    }

    /// Get thumbnail for a video at a specific timestamp
    func thumbnail(for source: VideoImageSource, at timestamp: TimeInterval) async -> UIImage? {
        let key = cacheKey(for: source, at: timestamp)

        // Check if already cached
        if let cached = cache[key] {
            return cached
        }

        // Check if generation is already in progress
        if let existingTask = generationTasks[key] {
            return await existingTask.value
        }

        // Start new generation task
        let task = Task { () -> UIImage? in
            let thumbnail = await generateThumbnail(for: source, at: timestamp)
            if let thumbnail = thumbnail {
                self.cacheThumbnail(thumbnail, for: key)
            }
            self.removeGenerationTask(for: key)
            return thumbnail
        }

        generationTasks[key] = task
        return await task.value
    }
    
    /// Manually store a thumbnail in the cache
    func storeThumbnail(_ thumbnail: UIImage, for source: VideoImageSource, at timestamp: TimeInterval) async {
        let key = cacheKey(for: source, at: timestamp)
        cache[key] = thumbnail
        print("✅ Stored bookmark thumbnail in cache for key: \(key)")
    }

    /// Cache a thumbnail
    private func cacheThumbnail(_ thumbnail: UIImage, for key: String) {
        cache[key] = thumbnail
    }

    /// Remove generation task
    private func removeGenerationTask(for key: String) {
        generationTasks.removeValue(forKey: key)
    }
    
    /// Generate thumbnail at specific timestamp
    private func generateThumbnail(for source: VideoImageSource, at timestamp: TimeInterval) async -> UIImage? {
        // Catalog viewers use the same downloaded ranges as playback, including
        // timeline thumbnails; remote files never masquerade as Photos assets.
        if let item = source.catalogItem {
            let retainedItem: AVPlayerItem? = await MainActor.run {
                guard CatalogMediaTransfer.shared.states[item.id] != nil || CatalogMediaTransfer.shared.localURL(for: item) != nil else { return nil }
                return CatalogMediaTransfer.shared.playerItem(for: item)
            }
            guard let retainedItem else { return nil }
            let image = await generateThumbnailFromAVAsset(retainedItem.asset, at: timestamp)
            withExtendedLifetime(retainedItem) {}
            return image
        }
        // Fetch the PHAsset
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [source.assetIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else { return nil }
        
        // Request AVAsset
        return await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            
            PHImageManager.default().requestAVAsset(
                forVideo: asset,
                options: options
            ) { avAsset, _, _ in
                guard let avAsset = avAsset else {
                    continuation.resume(returning: nil)
                    return
                }
                
                // Generate thumbnail
                Task {
                    let thumbnail = await self.generateThumbnailFromAVAsset(avAsset, at: timestamp)
                    continuation.resume(returning: thumbnail)
                }
            }
        }
    }
    
    /// Generate thumbnail from AVAsset at specific timestamp
    private func generateThumbnailFromAVAsset(_ asset: AVAsset, at timestamp: TimeInterval) async -> UIImage? {
        let imageGenerator = AVAssetImageGenerator(asset: asset)
        imageGenerator.appliesPreferredTrackTransform = true
        imageGenerator.requestedTimeToleranceAfter = .zero
        imageGenerator.requestedTimeToleranceBefore = .zero
        
        // Set a reasonable maximum size for thumbnails
        imageGenerator.maximumSize = CGSize(width: 160, height: 120) // 2x the display size
        
        let time = CMTime(seconds: timestamp, preferredTimescale: 600)
        
        do {
            let cgImage = try await imageGenerator.image(at: time).image
            return UIImage(cgImage: cgImage)
        } catch {
            print("Failed to generate thumbnail at \(timestamp): \(error)")
            return nil
        }
    }
    
    /// Get all thumbnail timestamps for a video duration
    func getThumbnailTimestamps(for duration: TimeInterval) -> [TimeInterval] {
        guard duration >= 900 else { // 15 minutes = 900 seconds
            return [] // Hide timeline for videos under 15 minutes
        }
        
        var timestamps: [TimeInterval] = [1.0] // Start at 1 second
        
        // Add timestamps at 15-minute intervals
        var currentTime: TimeInterval = 900 // 15 minutes
        while currentTime <= duration {
            timestamps.append(currentTime)
            currentTime += 900 // Add 15 minutes
        }
        
        return timestamps
    }
    
    /// Preload thumbnails for a video
    func preloadThumbnails(for source: VideoImageSource, duration: TimeInterval) {
        let timestamps = getPreviewTimestamps(for: duration, interval: 300)

        Task {
            for timestamp in timestamps {
                _ = await thumbnail(for: source, at: timestamp)
            }
        }
    }
    
    /// Clear all cached thumbnails
    func clearCache() {
        cache.removeAll()
        
        // Cancel all ongoing generation tasks
        for task in generationTasks.values {
            task.cancel()
        }
        generationTasks.removeAll()
    }
    
    /// Clear cached thumbnails for a specific video
    func clearCache(for source: VideoImageSource) {
        // Remove all cached thumbnails for this asset
        let keysToRemove = cache.keys.filter { $0.hasPrefix("\(source.contentIdentifier.count):\(source.contentIdentifier)|") }
        for key in keysToRemove {
            cache.removeValue(forKey: key)
        }
        
        // Cancel any ongoing generation tasks for this asset
        let tasksToCancel = generationTasks.filter { $0.key.hasPrefix("\(source.contentIdentifier.count):\(source.contentIdentifier)|") }
        for (key, task) in tasksToCancel {
            task.cancel()
            generationTasks.removeValue(forKey: key)
        }
    }
}
