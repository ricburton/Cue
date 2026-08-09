//
//  VideoPreviewCache.swift
//  Cue
//
//  Created for performance optimization
//

import Foundation
import AVFoundation
import Photos

class VideoPreviewCache {
    static let shared = VideoPreviewCache()

    // Increment this version when preview generation logic changes
    // This will clear old broken previews and regenerate them
    // v2: Fixed video orientation/rotation handling
    // v3: Reset all previews after async thumbnail cache rewrite
    // v4: Fixed filename sanitization for asset identifiers containing slashes
    private static let cacheVersion = 4

    private let cacheDirectory: URL
    private let fileManager = FileManager.default

    // In-flight generation tracking: dedupes concurrent requests for the same asset
    // so the grid cells and the background pre-generation pass never run two
    // AVAssetExportSessions for one video (they'd race on the same output file)
    private var pendingCompletions: [String: [(URL?) -> Void]] = [:]
    private let syncQueue = DispatchQueue(label: "com.cue.videoPreviewCache.sync")

    /// Sanitize asset identifier to be safe for use as a filename
    /// PHAsset identifiers can contain "/" characters which are invalid in filenames
    private func sanitizedFilename(for assetIdentifier: String) -> String {
        return assetIdentifier.replacingOccurrences(of: "/", with: "_")
    }

    private init() {
        // Create cache directory in app's documents directory
        let documentsPath = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        cacheDirectory = documentsPath.appendingPathComponent("VideoPreviews", isDirectory: true)

        // Create directory if it doesn't exist
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        // Check cache version and clear if outdated
        let versionKey = "VideoPreviewCacheVersion"
        let storedVersion = UserDefaults.standard.integer(forKey: versionKey)
        if storedVersion < VideoPreviewCache.cacheVersion {
            clearCache()
            UserDefaults.standard.set(VideoPreviewCache.cacheVersion, forKey: versionKey)
        }
    }
    
    /// Get the cached preview URL for a video asset identifier
    func getPreviewURL(for assetIdentifier: String) -> URL? {
        let filename = sanitizedFilename(for: assetIdentifier)
        let previewURL = cacheDirectory.appendingPathComponent("\(filename).mp4")
        if fileManager.fileExists(atPath: previewURL.path) {
            return previewURL
        }
        return nil
    }

    /// Check if a preview exists for the asset identifier
    func hasPreview(for assetIdentifier: String) -> Bool {
        let filename = sanitizedFilename(for: assetIdentifier)
        let previewURL = cacheDirectory.appendingPathComponent("\(filename).mp4")
        return fileManager.fileExists(atPath: previewURL.path)
    }
    
    /// Generate and cache a preview video for the given asset
    /// Returns the URL of the cached preview, or nil if generation failed
    func generatePreview(for assetIdentifier: String, completion: @escaping (URL?) -> Void) {
        // Check if already cached
        if let cachedURL = getPreviewURL(for: assetIdentifier) {
            completion(cachedURL)
            return
        }

        // Dedupe: if a generation for this asset is already in flight, just queue
        // the completion instead of starting a second export
        let isFirstRequest: Bool = syncQueue.sync {
            if pendingCompletions[assetIdentifier] != nil {
                pendingCompletions[assetIdentifier]?.append(completion)
                return false
            }
            pendingCompletions[assetIdentifier] = [completion]
            return true
        }
        guard isFirstRequest else { return }

        // Fetch the asset
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else {
            finishGeneration(for: assetIdentifier, url: nil)
            return
        }

        // Request the video asset
        let options = PHVideoRequestOptions()
        options.deliveryMode = .fastFormat
        options.isNetworkAccessAllowed = false

        // requestAVAsset can hang indefinitely (see CLAUDE.md); guard with a
        // timeout so a stuck request can't permanently block generation for
        // this asset now that requests are deduped through pendingCompletions
        var didStart = false
        let startOnce: (AVAsset?) -> Void = { [weak self] avAsset in
            let shouldProceed: Bool = self?.syncQueue.sync {
                if didStart { return false }
                didStart = true
                return true
            } ?? false
            guard shouldProceed, let self = self else { return }

            guard let avAsset = avAsset else {
                self.finishGeneration(for: assetIdentifier, url: nil)
                return
            }

            // Generate preview on background queue
            Task {
                let previewURL = await self.createPreviewVideo(from: avAsset, assetIdentifier: assetIdentifier)
                self.finishGeneration(for: assetIdentifier, url: previewURL)
            }
        }

        PHImageManager.default().requestAVAsset(
            forVideo: asset,
            options: options
        ) { avAsset, _, _ in
            startOnce(avAsset)
        }

        // Timeout: fail this request (callers can retry later) if Photos never calls back
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
            startOnce(nil)
        }
    }

    /// Deliver the result to every caller that requested this asset while
    /// generation was in flight. Completions run on the main queue.
    private func finishGeneration(for assetIdentifier: String, url: URL?) {
        let completions = syncQueue.sync {
            pendingCompletions.removeValue(forKey: assetIdentifier)
        } ?? []
        DispatchQueue.main.async {
            for completion in completions {
                completion(url)
            }
        }
    }
    
    /// Create a preview video from the source asset
    private func createPreviewVideo(from sourceAsset: AVAsset, assetIdentifier: String) async -> URL? {
        // Load duration asynchronously to avoid deprecation warning
        guard let loadedDuration = try? await sourceAsset.load(.duration) else {
            return nil
        }
        let duration = loadedDuration.seconds
        guard duration.isFinite && duration > 0 else {
            return nil
        }
        
        // Determine number of highlights (5-10) based on video length
        let numHighlights: Int
        if duration < 1800 { // Less than 30 minutes
            numHighlights = 5
        } else if duration < 3600 { // Less than 1 hour
            numHighlights = 7
        } else {
            numHighlights = 10
        }
        
        let highlightDuration: Double = 3.0 // 3 seconds per highlight

        // Calculate highlight start times (distributed throughout the video)
        var highlightTimes: [CMTime] = []
        let usableDuration = max(0, duration - highlightDuration)
        
        if usableDuration <= 0 {
            // Video is too short, just use the first 3 seconds
            highlightTimes = [.zero]
        } else {
            // Distribute highlights evenly throughout the video
            for i in 0..<numHighlights {
                let progress = Double(i) / Double(max(1, numHighlights - 1))
                let startTime = progress * usableDuration
                highlightTimes.append(CMTime(seconds: startTime, preferredTimescale: 600))
            }
        }
        
        // Create composition
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            return nil
        }
        
        // Audio track is optional (some videos might not have audio)
        let audioTrack = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        
        // Get source tracks
        guard let sourceVideoTrack = try? await sourceAsset.loadTracks(withMediaType: .video).first else {
            return nil
        }
        
        // Audio track is optional (some videos might not have audio)
        let sourceAudioTrack = try? await sourceAsset.loadTracks(withMediaType: .audio).first
        
        // Insert highlights into composition
        var currentTime = CMTime.zero
        for highlightStart in highlightTimes {
            let highlightRange = CMTimeRange(
                start: highlightStart,
                duration: CMTime(seconds: highlightDuration, preferredTimescale: 600)
            )
            
            do {
                try videoTrack.insertTimeRange(highlightRange, of: sourceVideoTrack, at: currentTime)
                // Only insert audio if both audio track and source audio track exist
                if let audioTrack = audioTrack, let sourceAudioTrack = sourceAudioTrack {
                    try audioTrack.insertTimeRange(highlightRange, of: sourceAudioTrack, at: currentTime)
                }
                currentTime = CMTimeAdd(currentTime, highlightRange.duration)
            } catch {
                print("Error inserting time range: \(error)")
                continue
            }
        }
        
        // Get video properties for export
        let naturalSize = try? await sourceVideoTrack.load(.naturalSize)
        let preferredTransform = try? await sourceVideoTrack.load(.preferredTransform)

        // Calculate the correct render size accounting for video rotation
        var renderSize = naturalSize ?? CGSize(width: 1920, height: 1080)
        var finalTransform = preferredTransform ?? .identity

        if let transform = preferredTransform, let size = naturalSize {
            // Check rotation angle from transform matrix
            let angle = atan2(transform.b, transform.a)

            // Check if video is rotated 90 or 270 degrees (portrait video)
            let isRotated90or270 = abs(abs(angle) - .pi / 2) < 0.01

            if isRotated90or270 {
                // Swap width and height for portrait videos
                renderSize = CGSize(width: size.height, height: size.width)

                // Adjust transform to properly position the rotated video
                if angle > 0 {
                    // 90 degree rotation (portrait right side up)
                    finalTransform = CGAffineTransform(translationX: size.height, y: 0).rotated(by: .pi / 2)
                } else {
                    // -90 degree rotation (portrait upside down)
                    finalTransform = CGAffineTransform(translationX: 0, y: size.width).rotated(by: -.pi / 2)
                }
            } else if abs(abs(angle) - .pi) < 0.01 {
                // 180 degree rotation (upside down landscape)
                renderSize = size
                finalTransform = CGAffineTransform(translationX: size.width, y: size.height).rotated(by: .pi)
            }
            // For 0 degree rotation (normal landscape), use default transform
        }

        // Create video composition for proper orientation
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        layerInstruction.setTransform(finalTransform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]
        
        // Export the composition
        let filename = sanitizedFilename(for: assetIdentifier)
        let outputURL = cacheDirectory.appendingPathComponent("\(filename).mp4")
        
        // Remove existing file if it exists
        try? fileManager.removeItem(at: outputURL)
        
        // Use LowQuality for faster export (2-3x faster than MediumQuality)
        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetLowQuality
        ) else {
            print("⚠️ Preview: Failed to create export session for \(assetIdentifier)")
            return nil
        }

        exportSession.videoComposition = videoComposition
        exportSession.shouldOptimizeForNetworkUse = true

        print("📹 Preview: Starting export for \(assetIdentifier)")
        do {
            try await exportSession.export(to: outputURL, as: .mp4)
            print("✅ Preview: Completed export for \(assetIdentifier)")
            return outputURL
        } catch {
            print("❌ Preview: Export failed for \(assetIdentifier): \(error.localizedDescription)")
            return nil
        }
    }
    
    /// Delete cached preview for an asset identifier
    func deletePreview(for assetIdentifier: String) {
        let filename = sanitizedFilename(for: assetIdentifier)
        let previewURL = cacheDirectory.appendingPathComponent("\(filename).mp4")
        try? fileManager.removeItem(at: previewURL)
    }
    
    /// Clear all cached previews
    func clearCache() {
        try? fileManager.removeItem(at: cacheDirectory)
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }
}

