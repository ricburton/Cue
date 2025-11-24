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
    
    private let cacheDirectory: URL
    private let fileManager = FileManager.default
    
    private init() {
        // Create cache directory in app's documents directory
        let documentsPath = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        cacheDirectory = documentsPath.appendingPathComponent("VideoPreviews", isDirectory: true)
        
        // Create directory if it doesn't exist
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }
    
    /// Get the cached preview URL for a video asset identifier
    func getPreviewURL(for assetIdentifier: String) -> URL? {
        let previewURL = cacheDirectory.appendingPathComponent("\(assetIdentifier).mp4")
        if fileManager.fileExists(atPath: previewURL.path) {
            return previewURL
        }
        return nil
    }
    
    /// Check if a preview exists for the asset identifier
    func hasPreview(for assetIdentifier: String) -> Bool {
        let previewURL = cacheDirectory.appendingPathComponent("\(assetIdentifier).mp4")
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
        
        // Fetch the asset
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else {
            completion(nil)
            return
        }
        
        // Request the video asset with high quality
        let options = PHVideoRequestOptions()
        options.deliveryMode = .highQualityFormat  // Use high quality for better preview rendering
        options.isNetworkAccessAllowed = false
        
        PHImageManager.default().requestAVAsset(
            forVideo: asset,
            options: options
        ) { [weak self] avAsset, _, _ in
            guard let self = self, let avAsset = avAsset else {
                completion(nil)
                return
            }
            
            // Generate preview on background queue
            Task {
                let previewURL = await self.createPreviewVideo(from: avAsset, assetIdentifier: assetIdentifier)
                await MainActor.run {
                    completion(previewURL)
                }
            }
        }
    }
    
    /// Create a preview video from the source asset
    private func createPreviewVideo(from sourceAsset: AVAsset, assetIdentifier: String) async -> URL? {
        let duration = sourceAsset.duration.seconds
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
        let totalPreviewDuration = Double(numHighlights) * highlightDuration
        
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
        
        // Create video composition for proper orientation with enhanced settings
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = naturalSize ?? CGSize(width: 1920, height: 1080)
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)  // 30 fps for smooth playback

        // Enable better rendering quality
        if #available(iOS 16.0, *) {
            videoComposition.sourceSampleDataTrackIDs = nil  // Use all available tracks
        }
        
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
        
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        if let transform = preferredTransform {
            layerInstruction.setTransform(transform, at: .zero)
        }
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]
        
        // Export the composition
        let outputURL = cacheDirectory.appendingPathComponent("\(assetIdentifier).mp4")
        
        // Remove existing file if it exists
        try? fileManager.removeItem(at: outputURL)

        // Use high quality preset for better rendering
        guard let exportSession = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighQuality  // Upgraded from MediumQuality
        ) else {
            return nil
        }

        exportSession.outputURL = outputURL
        exportSession.outputFileType = .mp4
        exportSession.videoComposition = videoComposition
        exportSession.shouldOptimizeForNetworkUse = true

        // Set metadata for better playback
        if #available(iOS 16.0, *) {
            exportSession.metadata = []  // Clear metadata to reduce overhead
        }
        
        await exportSession.export()
        
        if exportSession.status == .completed {
            return outputURL
        } else {
            print("Export failed with status: \(exportSession.status.rawValue)")
            if let error = exportSession.error {
                print("Export error: \(error.localizedDescription)")
            }
            return nil
        }
    }
    
    /// Delete cached preview for an asset identifier
    func deletePreview(for assetIdentifier: String) {
        let previewURL = cacheDirectory.appendingPathComponent("\(assetIdentifier).mp4")
        try? fileManager.removeItem(at: previewURL)
    }
    
    /// Clear all cached previews
    func clearCache() {
        try? fileManager.removeItem(at: cacheDirectory)
        try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }
}

