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
    private func cacheKey(for assetIdentifier: String, at timestamp: TimeInterval) -> String {
        return "\(assetIdentifier)_\(Int(timestamp))"
    }
    
    /// Check if thumbnail is already cached (fast check)
    func getCachedThumbnail(for assetIdentifier: String, at timestamp: TimeInterval) async -> UIImage? {
        let key = cacheKey(for: assetIdentifier, at: timestamp)
        return cache[key]
    }

    /// Get thumbnail for a video at a specific timestamp
    func thumbnail(for assetIdentifier: String, at timestamp: TimeInterval) async -> UIImage? {
        let key = cacheKey(for: assetIdentifier, at: timestamp)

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
            let thumbnail = await generateThumbnail(for: assetIdentifier, at: timestamp)
            if let thumbnail = thumbnail {
                await self.cacheThumbnail(thumbnail, for: key)
            }
            await self.removeGenerationTask(for: key)
            return thumbnail
        }

        generationTasks[key] = task
        return await task.value
    }
    
    /// Manually store a thumbnail in the cache
    func storeThumbnail(_ thumbnail: UIImage, for assetIdentifier: String, at timestamp: TimeInterval) async {
        let key = cacheKey(for: assetIdentifier, at: timestamp)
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
    private func generateThumbnail(for assetIdentifier: String, at timestamp: TimeInterval) async -> UIImage? {
        // Fetch the PHAsset
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else { return nil }
        
        // Request AVAsset
        return await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            // Fast format is plenty for 160x120 thumbnails and avoids pulling
            // the full-quality asset while the video is playing
            options.deliveryMode = .fastFormat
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

        // Timeline thumbnails sit at 15-minute intervals - a few seconds of
        // tolerance lets the generator grab the nearest keyframe instead of
        // decoding to the exact frame, which is dramatically cheaper at startup
        let tolerance = CMTime(seconds: 5, preferredTimescale: 600)
        imageGenerator.requestedTimeToleranceAfter = tolerance
        imageGenerator.requestedTimeToleranceBefore = tolerance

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
    func preloadThumbnails(for assetIdentifier: String, duration: TimeInterval) {
        let timestamps = getThumbnailTimestamps(for: duration)
        
        Task {
            for timestamp in timestamps {
                _ = await thumbnail(for: assetIdentifier, at: timestamp)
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
    func clearCache(for assetIdentifier: String) {
        // Remove all cached thumbnails for this asset
        let keysToRemove = cache.keys.filter { $0.hasPrefix(assetIdentifier) }
        for key in keysToRemove {
            cache.removeValue(forKey: key)
        }
        
        // Cancel any ongoing generation tasks for this asset
        let tasksToCancel = generationTasks.filter { $0.key.hasPrefix(assetIdentifier) }
        for (key, task) in tasksToCancel {
            task.cancel()
            generationTasks.removeValue(forKey: key)
        }
    }
}
