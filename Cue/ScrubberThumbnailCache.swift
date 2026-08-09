//
//  ScrubberThumbnailCache.swift
//  Cue
//
//  Async disk-based thumbnail cache for videos with proper concurrency
//

import Foundation
import UIKit
import Photos
import AVFoundation

/// Actor-based thumbnail cache that generates video frames with async/await
actor ScrubberThumbnailCache {
    static let shared = ScrubberThumbnailCache()

    // Increment this version to clear old cached thumbnails
    // v2: Added cache versioning
    // v3: Fixed filename sanitization for asset identifiers containing slashes
    private static let cacheVersion = 3

    private let cacheDirectory: URL
    private var generationTasks: [String: Task<UIImage?, Never>] = [:]
    private var activeGenerations = 0
    private let maxConcurrent = 3
    private var slotWaiters: [CheckedContinuation<Void, Never>] = []

    // In-memory layer over the disk cache so repeated cell appearances during
    // scrolling don't re-read and re-decode JPEGs from disk on the main thread.
    // NSCache is thread-safe and evicts automatically under memory pressure.
    private static let memoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 300
        return cache
    }()

    /// Sanitize asset identifier to be safe for use as a filename
    /// PHAsset identifiers can contain "/" characters which are invalid in filenames
    nonisolated private func sanitizedFilename(for assetIdentifier: String) -> String {
        return assetIdentifier.replacingOccurrences(of: "/", with: "_")
    }

    private init() {
        let cachesPath = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cacheDirectory = cachesPath.appendingPathComponent("VideoThumbnails", isDirectory: true)

        // Create directory
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        // Check cache version and clear if outdated
        let versionKey = "ScrubberThumbnailCacheVersion"
        let storedVersion = UserDefaults.standard.integer(forKey: versionKey)
        if storedVersion < ScrubberThumbnailCache.cacheVersion {
            try? FileManager.default.removeItem(at: cacheDirectory)
            try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            UserDefaults.standard.set(ScrubberThumbnailCache.cacheVersion, forKey: versionKey)
            print("📸 ThumbnailCache: Cleared old cache (version \(storedVersion) -> \(ScrubberThumbnailCache.cacheVersion))")
        }

        print("📸 ThumbnailCache: Initialized at \(cacheDirectory.path)")
    }

    /// Load thumbnail from memory or disk cache (synchronous, safe to call from anywhere)
    nonisolated func loadThumbnailSync(for assetIdentifier: String) -> UIImage? {
        if let cached = Self.memoryCache.object(forKey: assetIdentifier as NSString) {
            return cached
        }

        let filename = sanitizedFilename(for: assetIdentifier)
        let cachesPath = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let path = cachesPath.appendingPathComponent("VideoThumbnails/\(filename).jpg")

        if let image = UIImage(contentsOfFile: path.path) {
            Self.memoryCache.setObject(image, forKey: assetIdentifier as NSString)
            return image
        }
        return nil
    }

    /// Async load thumbnail - checks cache first, generates if needed
    func loadThumbnail(for assetIdentifier: String) async -> UIImage? {
        // Check disk cache first
        if let cached = loadThumbnailSync(for: assetIdentifier) {
            return cached
        }

        // Check if already generating (deduplication)
        if let existingTask = generationTasks[assetIdentifier] {
            return await existingTask.value
        }

        // Wait for slot if at max concurrency (continuation-based, no polling)
        await acquireSlot()

        // Work may have completed or become moot while we waited in the queue
        if let cached = loadThumbnailSync(for: assetIdentifier) {
            releaseSlot()
            return cached
        }
        if Task.isCancelled {
            releaseSlot()
            return nil
        }
        if let existingTask = generationTasks[assetIdentifier] {
            releaseSlot()
            return await existingTask.value
        }

        // Create generation task
        let task = Task<UIImage?, Never> {
            await generateThumbnailInternal(for: assetIdentifier)
        }
        generationTasks[assetIdentifier] = task

        let result = await task.value

        // Cleanup
        generationTasks.removeValue(forKey: assetIdentifier)
        releaseSlot()

        if let result = result {
            Self.memoryCache.setObject(result, forKey: assetIdentifier as NSString)
        }

        return result
    }

    private func acquireSlot() async {
        if activeGenerations < maxConcurrent {
            activeGenerations += 1
            return
        }
        // Slot is transferred by releaseSlot without decrementing the count
        await withCheckedContinuation { continuation in
            slotWaiters.append(continuation)
        }
    }

    private func releaseSlot() {
        if slotWaiters.isEmpty {
            activeGenerations -= 1
        } else {
            slotWaiters.removeFirst().resume()
        }
    }

    /// Internal generation - called within actor context
    private func generateThumbnailInternal(for assetIdentifier: String) async -> UIImage? {
        print("📸 ThumbnailCache: Generating thumbnail for \(assetIdentifier)")

        // Fetch PHAsset
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else {
            print("⚠️ ThumbnailCache: Failed to fetch asset")
            return nil
        }

        // Request video asset with timeout
        let avAsset: AVAsset? = await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .fastFormat

            var hasResumed = false
            let resumeOnce: (AVAsset?) -> Void = { result in
                guard !hasResumed else { return }
                hasResumed = true
                continuation.resume(returning: result)
            }

            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                resumeOnce(avAsset)
            }

            // Timeout after 5 seconds
            Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                resumeOnce(nil)
            }
        }

        guard let avAsset = avAsset else {
            print("⚠️ ThumbnailCache: Failed to get AVAsset (timeout or error)")
            return nil
        }

        // Get duration
        let duration: Double
        do {
            let durationTime = try await avAsset.load(.duration)
            duration = CMTimeGetSeconds(durationTime)
        } catch {
            print("⚠️ ThumbnailCache: Failed to load duration: \(error)")
            duration = 10 // Default assumption
        }

        print("📸 ThumbnailCache: Video duration: \(duration)s")

        // Generate thumbnail
        let generator = AVAssetImageGenerator(asset: avAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 200, height: 200)

        // Calculate time points
        let timePoints = calculateTimePoints(for: duration)

        var bestImage: UIImage?
        var bestBrightness: Double = 0

        for timeInSeconds in timePoints {
            guard timeInSeconds < duration else { continue }

            let time = CMTime(seconds: timeInSeconds, preferredTimescale: 600)

            // Generate frame with timeout
            let image: UIImage? = await withCheckedContinuation { continuation in
                var hasResumed = false
                let resumeOnce: (UIImage?) -> Void = { result in
                    guard !hasResumed else { return }
                    hasResumed = true
                    continuation.resume(returning: result)
                }

                generator.generateCGImageAsynchronously(for: time) { cgImage, _, error in
                    if let cgImage = cgImage {
                        resumeOnce(UIImage(cgImage: cgImage))
                    } else {
                        resumeOnce(nil)
                    }
                }

                // Timeout after 2 seconds per frame
                Task {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    resumeOnce(nil)
                }
            }

            guard let image = image else { continue }

            let brightness = calculateBrightness(image)

            if brightness > bestBrightness {
                bestBrightness = brightness
                bestImage = image
            }

            // Good enough frame found
            if brightness > 20 {
                print("✅ ThumbnailCache: Found good frame at \(String(format: "%.1f", timeInSeconds))s")
                break
            }
        }

        // Save to cache
        if let finalImage = bestImage, let jpegData = finalImage.jpegData(compressionQuality: 0.8) {
            let filename = sanitizedFilename(for: assetIdentifier)
            let path = cacheDirectory.appendingPathComponent("\(filename).jpg")
            try? jpegData.write(to: path)
            print("✅ ThumbnailCache: Saved thumbnail for \(assetIdentifier)")
        }

        return bestImage
    }

    private func calculateTimePoints(for duration: Double) -> [Double] {
        if duration > 10 {
            return [duration * 0.10, duration * 0.25, duration * 0.40, duration * 0.50, 2.0, 5.0]
        } else if duration > 3 {
            return [2.0, 1.0, duration * 0.5, 0.5]
        } else {
            return [0.5, duration * 0.5, 1.0, 0.1]
        }
    }

    /// Calculate average brightness of an image (0-255)
    nonisolated private func calculateBrightness(_ image: UIImage) -> Double {
        guard let cgImage = image.cgImage else { return 0 }

        let width = cgImage.width
        let height = cgImage.height
        let bytesPerPixel = 4
        let bytesPerRow = bytesPerPixel * width
        let bitsPerComponent = 8

        var pixelData = [UInt8](repeating: 0, count: width * height * bytesPerPixel)

        guard let context = CGContext(
            data: &pixelData,
            width: width,
            height: height,
            bitsPerComponent: bitsPerComponent,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return 0
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var totalBrightness: Double = 0
        let sampleCount = 100
        let step = max(1, pixelData.count / (sampleCount * 4))

        for i in stride(from: 0, to: pixelData.count - 3, by: step * 4) {
            let r = Double(pixelData[i])
            let g = Double(pixelData[i + 1])
            let b = Double(pixelData[i + 2])
            totalBrightness += (r + g + b) / 3.0
        }

        return totalBrightness / Double(sampleCount)
    }

    /// Clear all cached thumbnails
    func clearCache() {
        Self.memoryCache.removeAllObjects()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        print("🗑️ ThumbnailCache: Cleared cache")
    }
}
