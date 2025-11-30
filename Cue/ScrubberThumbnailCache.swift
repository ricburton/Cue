//
//  ScrubberThumbnailCache.swift
//  Cue
//
//  Simple disk-based thumbnail cache for videos
//

import Foundation
import UIKit
import Photos
import AVFoundation

/// Simple thumbnail cache that generates video frames with concurrency control
class ScrubberThumbnailCache {
    static let shared = ScrubberThumbnailCache()

    private let cacheDirectory: URL
    private let semaphore = DispatchSemaphore(value: 3)  // Max 3 concurrent generations
    private var generatingSet = Set<String>()
    private let lock = NSLock()

    private init() {
        let cachesPath = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cacheDirectory = cachesPath.appendingPathComponent("VideoThumbnails", isDirectory: true)

        // Create directory
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        print("📸 ThumbnailCache: Initialized at \(cacheDirectory.path)")
    }

    /// Synchronously load thumbnail from disk
    func loadThumbnail(for assetIdentifier: String) -> UIImage? {
        let path = cacheDirectory.appendingPathComponent("\(assetIdentifier).jpg")

        if let image = UIImage(contentsOfFile: path.path) {
            return image
        }

        return nil
    }

    /// Generate thumbnail for a video asset (synchronous, blocking call with concurrency control)
    func generateThumbnail(for assetIdentifier: String) -> UIImage? {
        // Check if already cached first (fast path)
        if let cached = loadThumbnail(for: assetIdentifier) {
            return cached
        }

        // Check if already generating
        lock.lock()
        if generatingSet.contains(assetIdentifier) {
            lock.unlock()
            // Wait a bit and check cache again
            Thread.sleep(forTimeInterval: 0.5)
            return loadThumbnail(for: assetIdentifier)
        }
        generatingSet.insert(assetIdentifier)
        lock.unlock()

        // Wait for available slot (max 3 concurrent)
        semaphore.wait()
        defer {
            semaphore.signal()
            lock.lock()
            generatingSet.remove(assetIdentifier)
            lock.unlock()
        }

        print("📸 ThumbnailCache: Generating thumbnail for \(assetIdentifier)")

        // Fetch PHAsset
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else {
            print("⚠️ ThumbnailCache: Failed to fetch asset")
            return nil
        }

        // Use semaphore to make async call synchronous
        var resultImage: UIImage?
        let requestSemaphore = DispatchSemaphore(value: 0)

        // Request video asset
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false  // Only local videos
        options.deliveryMode = .fastFormat

        PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
            defer { requestSemaphore.signal() }

            guard let avAsset = avAsset else {
                if let info = info {
                    print("⚠️ ThumbnailCache: Failed to get AVAsset - info: \(info)")
                } else {
                    print("⚠️ ThumbnailCache: Failed to get AVAsset - no info")
                }
                return
            }

            // Get video duration to calculate smart time points
            // Use async load for duration to avoid deprecation warning
            var duration: Double = 0
            let durationSemaphore = DispatchSemaphore(value: 0)
            Task {
                if let loadedDuration = try? await avAsset.load(.duration) {
                    duration = CMTimeGetSeconds(loadedDuration)
                }
                durationSemaphore.signal()
            }
            durationSemaphore.wait()
            print("📸 ThumbnailCache: Video duration: \(duration)s")

            // Generate thumbnail using AVAssetImageGenerator
            let generator = AVAssetImageGenerator(asset: avAsset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 200, height: 200)

            // Calculate time points based on video duration
            var timePoints: [Double] = []
            if duration > 10 {
                // For longer videos, try at 10%, 25%, 40%, 50% of duration
                timePoints = [
                    duration * 0.10,
                    duration * 0.25,
                    duration * 0.40,
                    duration * 0.50,
                    2.0,
                    5.0
                ]
            } else if duration > 3 {
                // For medium videos, try a few fixed points
                timePoints = [2.0, 1.0, duration * 0.5, 0.5]
            } else {
                // For short videos, try beginning and middle
                timePoints = [0.5, duration * 0.5, 1.0, 0.1]
            }

            // Keep track of all frames and their brightness
            var bestImage: UIImage?
            var bestBrightness: Double = 0

            for timeInSeconds in timePoints {
                // Skip if time exceeds duration
                guard timeInSeconds < duration else { continue }

                let time = CMTime(seconds: timeInSeconds, preferredTimescale: 600)
                var generatedImage: UIImage?
                let imageSemaphore = DispatchSemaphore(value: 0)

                generator.generateCGImageAsynchronously(for: time) { cgImage, actualTime, error in
                    defer { imageSemaphore.signal() }

                    if let error = error {
                        print("⚠️ ThumbnailCache: Failed at \(String(format: "%.1f", timeInSeconds))s: \(error)")
                        return
                    }

                    guard let cgImage = cgImage else { return }
                    generatedImage = UIImage(cgImage: cgImage)
                }

                imageSemaphore.wait()

                guard let image = generatedImage else { continue }

                // Calculate brightness
                let brightness = self.calculateBrightness(image)
                print("📸 ThumbnailCache: Frame at \(String(format: "%.1f", timeInSeconds))s - brightness: \(String(format: "%.1f", brightness))")

                // Keep track of brightest image
                if brightness > bestBrightness {
                    bestBrightness = brightness
                    bestImage = image
                }

                // If we find a good bright frame, use it immediately
                if brightness > 20 {
                    print("✅ ThumbnailCache: Found good frame at \(String(format: "%.1f", timeInSeconds))s")
                    resultImage = image
                    break
                }
            }

            // If no good frame found, use the brightest one we got
            if resultImage == nil && bestImage != nil {
                print("⚠️ ThumbnailCache: No bright frame found, using brightest (\(String(format: "%.1f", bestBrightness)))")
                resultImage = bestImage
            }

            // Save to cache if we got anything
            if let finalImage = resultImage, let jpegData = finalImage.jpegData(compressionQuality: 0.8) {
                let path = self.cacheDirectory.appendingPathComponent("\(assetIdentifier).jpg")
                try? jpegData.write(to: path)
                print("✅ ThumbnailCache: Saved thumbnail")
            } else {
                print("⚠️ ThumbnailCache: Failed to generate any thumbnail")
            }
        }

        // Wait for completion (timeout after 10 seconds for longer videos)
        _ = requestSemaphore.wait(timeout: .now() + 10.0)

        return resultImage
    }

    /// Calculate average brightness of an image (0-255)
    private func calculateBrightness(_ image: UIImage) -> Double {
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

        // Sample pixels to calculate average brightness
        var totalBrightness: Double = 0
        let sampleCount = 100
        let step = max(1, pixelData.count / (sampleCount * 4))

        for i in stride(from: 0, to: pixelData.count - 3, by: step * 4) {
            let r = Double(pixelData[i])
            let g = Double(pixelData[i + 1])
            let b = Double(pixelData[i + 2])
            totalBrightness += (r + g + b) / 3.0
        }

        let avgBrightness = totalBrightness / Double(sampleCount)
        return avgBrightness
    }

    /// Clear all cached thumbnails
    func clearCache() {
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        print("🗑️ ThumbnailCache: Cleared cache")
    }
}
