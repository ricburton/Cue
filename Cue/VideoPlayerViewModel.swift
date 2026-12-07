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
    @Published var isLoading = false  // Track loading state

    private var unresolvedVideoIdentifiers = Set<String>()
    private var applyingCatalog = false
    private var catalogSubscription: AnyCancellable?
    private var loadingSavedVideos = false
    private let imageManager = PHCachingImageManager()
    private let quickThumbnailSize = CGSize(width: 80, height: 80)
    private let regularThumbnailSize = CGSize(width: 150, height: 150)
    private let savedVideosKey = "savedVideoIdentifiers"

    init() {
        // Check if we have saved videos
        if let identifiers = UserDefaults.standard.array(forKey: savedVideosKey) as? [String],
           !identifiers.isEmpty {
            isLoading = true  // Start in loading state if we have videos
        }
        loadSavedVideos()
        catalogSubscription = MediaCatalogStore.shared.$items.sink { [weak self] items in
            guard let self else { return }
            self.applyingCatalog = true
            self.videos = self.videos.filter { $0.catalogItem == nil } + items.filter { $0.kind == .video }.map(\.videoItem)
            self.applyingCatalog = false
        }
    }
    
    private func saveVideos() {
        // Save video identifiers to UserDefaults
        guard !loadingSavedVideos, !applyingCatalog else { return }
        let imported = videos.filter { $0.catalogItem == nil }.map { $0.id }
        // A recovered reference is now represented by a real item. Keeping it in
        // the unresolved set would undo a later explicit removal in the picker.
        unresolvedVideoIdentifiers.subtract(imported)
        let existing = UserDefaults.standard.stringArray(forKey: savedVideosKey) ?? []
        let identifiers = VideoLibraryPersistence.identifiers(
            existing: existing,
            imported: imported,
            unresolved: unresolvedVideoIdentifiers
        )
        guard identifiers != existing else { return }
        UserDefaults.standard.set(identifiers, forKey: savedVideosKey)
    }

    private func fetchAssets(for identifiers: [String]) -> [String: PHAsset] {
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var assets: [String: PHAsset] = [:]

        fetchResult.enumerateObjects { asset, _, _ in
            assets[asset.localIdentifier] = asset
        }

        return assets
    }
    
    private func loadSavedVideos() {
        // Load saved video identifiers from UserDefaults
        guard let identifiers = UserDefaults.standard.array(forKey: savedVideosKey) as? [String] else {
            return
        }

        loadingSavedVideos = true
        Task {
            let assets = fetchAssets(for: identifiers)
            self.unresolvedVideoIdentifiers = Set(identifiers).subtracting(assets.keys)

            // Warm up the cache so subsequent thumbnail requests are faster
            if !assets.isEmpty {
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = false
                options.deliveryMode = .fastFormat
                options.resizeMode = .fast

                imageManager.startCachingImages(
                    for: Array(assets.values),
                    targetSize: regularThumbnailSize,
                    contentMode: .aspectFill,
                    options: options
                )
            }

            // STEP 1: Load basic video info FAST (no thumbnails) - show videos immediately
            var quickVideos: [VideoItem] = []

            // Load basic info first (very fast, no I/O)
            for identifier in identifiers {
                guard let asset = assets[identifier], asset.mediaType == .video else { continue }

                // Get basic info (fast, no network needed)
                let duration = asset.duration
                let name = asset.value(forKey: "filename") as? String ?? "Video"
                let placeholderURL = URL(string: "placeholder://\(identifier)")!
                
                // Create video WITHOUT thumbnail initially for fastest display
                let video = VideoItem(
                    id: identifier,
                    name: name,
                    url: placeholderURL,
                    thumbnail: nil, // Will load lazily
                    duration: duration,
                    assetIdentifier: identifier
                )
                quickVideos.append(video)
            }
            
            // Show videos immediately (sorted by duration) - no thumbnails yet
            await MainActor.run {
                self.videos = quickVideos.sorted { $0.duration > $1.duration } + MediaCatalogStore.shared.items.filter { $0.kind == .video }.map(\.videoItem)
                self.isLoading = false  // Done loading basic info
                self.loadingSavedVideos = false
            }
            
            // STEP 1.5: Load thumbnails lazily with limited concurrency
            // Reduced concurrency and batched updates to minimize UI jank
            let maxConcurrent = 3  // Reduced from 6 to reduce CPU pressure
            let batchSize = 3  // Update UI in batches instead of one-by-one

            await withTaskGroup(of: (String, UIImage?).self) { group in
                var index = 0
                var pendingUpdates: [(identifier: String, thumbnail: UIImage?)] = []

                // Start initial batch
                for _ in 0..<min(maxConcurrent, identifiers.count) {
                    guard index < identifiers.count else { break }
                    let identifier = identifiers[index]
                    index += 1

                    group.addTask { [weak self] in
                        guard let self = self, let asset = assets[identifier] else { return (identifier, nil) }
                        guard asset.mediaType == .video else {
                            print("⚠️ Failed to fetch asset for identifier: \(identifier)")
                            return (identifier, nil)
                        }
                        let thumbnail = await self.generateQuickThumbnail(for: asset)
                        if thumbnail == nil {
                            print("⚠️ Failed to generate thumbnail for: \(asset.value(forKey: "filename") as? String ?? "unknown")")
                        }
                        return (identifier, thumbnail)
                    }
                }

                // Process results and start new tasks as they complete
                for await (identifier, thumbnail) in group {
                    // Collect updates in a batch
                    pendingUpdates.append((identifier: identifier, thumbnail: thumbnail))

                    // Apply batched updates to reduce UI churn
                    if pendingUpdates.count >= batchSize || index >= identifiers.count {
                        let updates = pendingUpdates
                        pendingUpdates.removeAll()

                        await MainActor.run {
                            // One assignment per batch: each write to `videos` publishes and runs its didSet save.
                            var updated = self.videos
                            for update in updates {
                                if let videoIndex = updated.firstIndex(where: { $0.id == update.identifier }) {
                                    let existingVideo = updated[videoIndex]
                                    if existingVideo.thumbnail == nil {
                                        let updatedVideo = VideoItem(
                                            id: existingVideo.id,
                                            name: existingVideo.name,
                                            url: existingVideo.url,
                                            thumbnail: update.thumbnail,
                                            duration: existingVideo.duration,
                                            assetIdentifier: existingVideo.assetIdentifier
                                        )
                                        updated[videoIndex] = updatedVideo
                                    }
                                }
                            }
                            self.videos = updated
                        }
                    }

                    // Start next task if available
                    if index < identifiers.count {
                        let nextIdentifier = identifiers[index]
                        index += 1

                        group.addTask { [weak self] in
                            guard let self = self, let asset = assets[nextIdentifier] else { return (nextIdentifier, nil) }
                            guard asset.mediaType == .video else {
                                print("⚠️ Failed to fetch asset for identifier: \(nextIdentifier)")
                                return (nextIdentifier, nil)
                            }
                            let thumbnail = await self.generateQuickThumbnail(for: asset)
                            if thumbnail == nil {
                                print("⚠️ Failed to generate thumbnail for: \(asset.value(forKey: "filename") as? String ?? "unknown")")
                            }
                            return (nextIdentifier, thumbnail)
                        }
                    }
                }

                // Apply any remaining updates
                if !pendingUpdates.isEmpty {
                    await MainActor.run {
                        // One assignment per batch: each write to `videos` publishes and runs its didSet save.
                        var updated = self.videos
                        for update in pendingUpdates {
                            if let videoIndex = updated.firstIndex(where: { $0.id == update.identifier }) {
                                let existingVideo = updated[videoIndex]
                                if existingVideo.thumbnail == nil {
                                    let updatedVideo = VideoItem(
                                        id: existingVideo.id,
                                        name: existingVideo.name,
                                        url: existingVideo.url,
                                        thumbnail: update.thumbnail,
                                        duration: existingVideo.duration,
                                        assetIdentifier: existingVideo.assetIdentifier
                                    )
                                    updated[videoIndex] = updatedVideo
                                }
                            }
                        }
                        self.videos = updated
                    }
                }
            }

            // Thumbnails are now generated on-demand when displayed

            // STEP 2: Generate previews in background with parallel processing
            // Generate 2 previews at a time for faster completion
            Task(priority: .background) {
                let identifiersNeedingPreviews = identifiers.filter { identifier in
                    !VideoPreviewCache.shared.hasPreview(for: identifier)
                }

                print("📹 Preview: Need to generate \(identifiersNeedingPreviews.count) previews")

                await withTaskGroup(of: Void.self) { group in
                    var activeCount = 0
                    let maxConcurrent = 2

                    for identifier in identifiersNeedingPreviews {
                        // Wait if we have max concurrent tasks running
                        if activeCount >= maxConcurrent {
                            await group.next()
                            activeCount -= 1
                        }

                        group.addTask {
                            await withCheckedContinuation { continuation in
                                Task { @MainActor in
                                    VideoPreviewCache.shared.generatePreview(for: identifier) { _ in
                                        continuation.resume()
                                    }
                                }
                            }
                        }
                        activeCount += 1
                    }

                    // Wait for remaining tasks
                    await group.waitForAll()
                }

                print("📹 Preview: All previews generated")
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

            // Thumbnails are now generated on-demand when displayed

            // Generate previews for new videos in background (non-blocking)
            for video in loadedVideos {
                let assetIdentifier = video.assetIdentifier ?? video.id
                // Generate preview in background - don't wait for it
                Task(priority: .background) {
                    await MainActor.run {
                        VideoPreviewCache.shared.generatePreview(for: assetIdentifier) { _ in
                            // Preview generated, will be used next time thumbnail loads
                        }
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
                    if info[PHImageErrorKey] is Error {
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
    
    private func generateQuickThumbnail(for asset: PHAsset) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = false
        options.deliveryMode = .fastFormat  // Even faster than opportunistic
        options.isNetworkAccessAllowed = false // Don't wait for network
        options.resizeMode = .fast // Use fast resize

        return await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            var hasResumed = false
            // Use very small size for fastest loading (80x80 for initial display)
            imageManager.requestImage(
                for: asset,
                targetSize: quickThumbnailSize,
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                // Ensure we only resume once
                guard !hasResumed else { return }

                // Accept ANY image immediately (even degraded) for fastest display
                if let image = image {
                    hasResumed = true
                    continuation.resume(returning: image)
                    return
                }

                // Check for errors or cancellation
                if let info = info {
                    if let error = info[PHImageErrorKey] as? Error {
                        print("⚠️ PHImageManager error: \(error.localizedDescription)")
                        hasResumed = true
                        continuation.resume(returning: nil)
                        return
                    }
                    if let cancelled = info[PHImageCancelledKey] as? Bool, cancelled {
                        hasResumed = true
                        continuation.resume(returning: nil)
                        return
                    }
                }
            }

            // Reduced timeout to 0.5 seconds for faster failure recovery
            Task {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if !hasResumed {
                    hasResumed = true
                    print("⚠️ Thumbnail generation timed out for asset")
                    continuation.resume(returning: nil)
                }
            }
        }
    }
    
    private func generateThumbnail(for asset: PHAsset) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = false
        options.deliveryMode = .opportunistic // Accept degraded images immediately
        options.isNetworkAccessAllowed = false // Don't wait for network
        options.resizeMode = .fast // Use fast resize

        return await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            var hasResumed = false
            // Use smaller size for faster loading (150x150 is plenty for thumbnails)
            imageManager.requestImage(
                for: asset,
                targetSize: regularThumbnailSize, // Smaller = faster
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
            
            // Timeout after 1.5 seconds to prevent hanging
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if !hasResumed {
                    hasResumed = true
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
