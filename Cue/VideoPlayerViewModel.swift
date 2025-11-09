//
//  VideoPlayerViewModel.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI
import PhotosUI
import AVFoundation
import Photos
import Combine

class VideoPlayerViewModel: ObservableObject {
    @Published var videos: [VideoItem] = [] {
        didSet {
            saveVideos()
        }
    }
    @Published var selectedItems: [PhotosPickerItem] = [] {
        didSet {
            loadVideos()
        }
    }
    
    private let savedVideosKey = "savedVideoIdentifiers"
    
    init() {
        loadSavedVideos()
    }
    
    private func saveVideos() {
        // Save video identifiers to UserDefaults
        let identifiers = videos.map { $0.id }
        UserDefaults.standard.set(identifiers, forKey: savedVideosKey)
    }
    
    private func loadSavedVideos() {
        // Load saved video identifiers from UserDefaults
        guard let identifiers = UserDefaults.standard.array(forKey: savedVideosKey) as? [String] else {
            return
        }
        
        Task {
            // STEP 1: Load basic video info FAST (no thumbnails) - show videos immediately
            var quickVideos: [VideoItem] = []
            
            for identifier in identifiers {
                let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
                guard let asset = fetchResult.firstObject, asset.mediaType == .video else { continue }
                
                // Get basic info (fast, no network needed)
                let duration = asset.duration
                let name = asset.value(forKey: "filename") as? String ?? "Video"
                let placeholderURL = URL(string: "placeholder://\(identifier)")!
                
                // Create video immediately WITHOUT thumbnail
                let video = VideoItem(
                    id: identifier,
                    name: name,
                    url: placeholderURL,
                    thumbnail: nil, // Will load in background
                    duration: duration,
                    assetIdentifier: identifier
                )
                quickVideos.append(video)
            }
            
            // Show videos immediately (sorted by duration)
            await MainActor.run {
                self.videos = quickVideos.sorted { $0.duration > $1.duration }
            }
            
            // STEP 1.5: Generate previews in background for all videos (non-blocking)
            // This ensures previews are ready when thumbnails need them
            Task.detached(priority: .background) {
                for identifier in identifiers {
                    // Check if preview already exists
                    if !VideoPreviewCache.shared.hasPreview(for: identifier) {
                        // Generate preview in background
                        VideoPreviewCache.shared.generatePreview(for: identifier) { _ in
                            // Preview generated, will be used next time thumbnail loads
                        }
                    }
                }
            }
            
            // STEP 2: Load thumbnails in parallel in background (high concurrency)
            await withTaskGroup(of: (String, UIImage?).self) { group in
                // Load all thumbnails concurrently
                for identifier in identifiers {
                    group.addTask {
                        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
                        guard let asset = fetchResult.firstObject else { return (identifier, nil) }
                        let thumbnail = await self.generateThumbnail(for: asset)
                        return (identifier, thumbnail)
                    }
                }
                
                // Update videos as thumbnails become available (immediately)
                for await (identifier, thumbnail) in group {
                    await MainActor.run {
                        if let index = self.videos.firstIndex(where: { $0.id == identifier }) {
                            let existingVideo = self.videos[index]
                            // Create new video with thumbnail
                            let updatedVideo = VideoItem(
                                id: existingVideo.id,
                                name: existingVideo.name,
                                url: existingVideo.url,
                                thumbnail: thumbnail,
                                duration: existingVideo.duration,
                                assetIdentifier: existingVideo.assetIdentifier
                            )
                            self.videos[index] = updatedVideo
                        }
                    }
                }
            }
        }
    }
    
    private func loadVideo(fromIdentifier identifier: String) async -> VideoItem? {
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = fetchResult.firstObject else { return nil }
        guard asset.mediaType == .video else { return nil }
        
        // Get duration and name (fast, no network needed)
        let duration = asset.duration
        let name = asset.value(forKey: "filename") as? String ?? "Video"
        let placeholderURL = URL(string: "placeholder://\(identifier)")!
        
        // Get thumbnail (can be nil initially for faster loading)
        let thumbnail = await generateThumbnail(for: asset)
        
        return VideoItem(
            id: identifier,
            name: name,
            url: placeholderURL,
            thumbnail: thumbnail,
            duration: duration,
            assetIdentifier: identifier
        )
    }
    
    private func loadVideos() {
        Task {
            var loadedVideos: [VideoItem] = []
            
            for item in selectedItems {
                if let videoItem = await loadVideo(from: item) {
                    loadedVideos.append(videoItem)
                }
            }
            
            await MainActor.run {
                // Merge with existing videos, avoiding duplicates
                let existingIds = Set(self.videos.map { $0.id })
                let uniqueNewVideos = loadedVideos.filter { !existingIds.contains($0.id) }
                
                self.videos.append(contentsOf: uniqueNewVideos)
                self.videos.sort { $0.duration > $1.duration }
                // saveVideos() is called automatically via didSet
            }
            
            // Generate previews for new videos in background (non-blocking)
            for video in loadedVideos {
                let assetIdentifier = video.assetIdentifier ?? video.id
                // Generate preview in background - don't wait for it
                Task.detached(priority: .background) {
                    VideoPreviewCache.shared.generatePreview(for: assetIdentifier) { _ in
                        // Preview generated, will be used next time thumbnail loads
                    }
                }
            }
        }
    }
    
    private func loadVideo(from item: PhotosPickerItem) async -> VideoItem? {
        guard let identifier = item.itemIdentifier else { return nil }
        
        // Get the PHAsset
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = fetchResult.firstObject else { return nil }
        
        // Get video URL
        var videoURL: URL?
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        
        var hasError = false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            PHImageManager.default().requestAVAsset(
                forVideo: asset,
                options: options
            ) { avAsset, _, info in
                // Check if there's an error in the info dictionary
                if let info = info {
                    if let error = info[PHImageErrorKey] as? Error {
                        // Error occurred (could be iCloud access issue)
                        hasError = true
                    } else if let cancelled = info[PHImageCancelledKey] as? Bool, cancelled {
                        // Request was cancelled
                        hasError = true
                    }
                }
                
                // Only get URL if we have a valid asset and no error
                if !hasError, let urlAsset = avAsset as? AVURLAsset {
                    videoURL = urlAsset.url
                }
                
                continuation.resume()
            }
        }
        
        // If there was an error or no URL was obtained, return nil
        // This gracefully skips videos that can't be loaded (e.g., iCloud videos not downloaded)
        if hasError || videoURL == nil {
            return nil
        }
        
        guard let url = videoURL else { return nil }
        
        // Get thumbnail
        let thumbnail = await generateThumbnail(for: asset)
        
        // Get duration
        let duration = asset.duration
        
        // Get name
        let name = asset.value(forKey: "filename") as? String ?? "Video"
        
        return VideoItem(
            id: identifier,
            name: name,
            url: url,
            thumbnail: thumbnail,
            duration: duration
        )
    }
    
    private func generateThumbnail(for asset: PHAsset) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = false
        options.deliveryMode = .fastFormat // Use fastFormat for fastest loading
        options.isNetworkAccessAllowed = false // Don't wait for network
        options.resizeMode = .fast // Use fast resize
        
        return await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            var hasResumed = false
            // Use much smaller size for faster loading (150x150 is plenty for thumbnails)
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 150, height: 150), // Smaller = faster
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                // Ensure we only resume once
                guard !hasResumed else { return }
                
                // Accept degraded images immediately for faster display
                if let info = info {
                    if let cancelled = info[PHImageCancelledKey] as? Bool, cancelled {
                        hasResumed = true
                        continuation.resume(returning: nil)
                        return
                    }
                    // Accept degraded images for faster initial display
                    if let degraded = info[PHImageResultIsDegradedKey] as? Bool, degraded {
                        if let image = image {
                            hasResumed = true
                            continuation.resume(returning: image)
                            return
                        }
                    }
                }
                
                // If we have an image, use it immediately
                if let image = image {
                    hasResumed = true
                    continuation.resume(returning: image)
                    return
                }
            }
            
            // Timeout after 2 seconds to prevent hanging
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if !hasResumed {
                    hasResumed = true
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

