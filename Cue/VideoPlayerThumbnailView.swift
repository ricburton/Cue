    //
//  VideoPlayerThumbnailView.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI
import AVKit
import AVFoundation
import Photos

// Preview video cache manager
class VideoPreviewCache {
    static let shared = VideoPreviewCache()
    private let cacheDirectory: URL
    
    private init() {
        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        cacheDirectory = cacheDir.appendingPathComponent("VideoPreviews", isDirectory: true)
        
        // Create cache directory if it doesn't exist
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }
    
    func previewURL(for identifier: String) -> URL {
        return cacheDirectory.appendingPathComponent("\(identifier).mp4")
    }
    
    func hasPreview(for identifier: String) -> Bool {
        let url = previewURL(for: identifier)
        return FileManager.default.fileExists(atPath: url.path)
    }
    
    func savePreview(data: Data, for identifier: String) {
        let url = previewURL(for: identifier)
        try? data.write(to: url)
    }
}

struct VideoPlayerThumbnailView: UIViewRepresentable {
    let assetIdentifier: String
    let size: CGFloat
    
    func makeUIView(context: Context) -> UIView {
        let containerView = UIView()
        containerView.backgroundColor = .black
        containerView.clipsToBounds = true
        containerView.layer.cornerRadius = 3
        containerView.layer.cornerCurve = .continuous
        
        // Create image view for blurred placeholder thumbnail
        let imageView = UIImageView()
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.frame = CGRect(x: 0, y: 0, width: size, height: size)
        imageView.layer.cornerRadius = 3
        imageView.layer.cornerCurve = .continuous
        containerView.addSubview(imageView)
        
        // Create player layer
        let playerLayer = AVPlayerLayer()
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.frame = CGRect(x: 0, y: 0, width: size, height: size)
        playerLayer.opacity = 0.0 // Start hidden, fade in when ready
        containerView.layer.addSublayer(playerLayer)
        
        // Store references in coordinator
        context.coordinator.playerLayer = playerLayer
        context.coordinator.containerView = containerView
        context.coordinator.placeholderImageView = imageView
        
        // Skip placeholder thumbnail - just load video preview directly (faster)
        // context.coordinator.loadPlaceholderThumbnail(assetIdentifier: assetIdentifier, size: size)
        context.coordinator.loadAndPlayVideo(assetIdentifier: assetIdentifier)
        
        return containerView
    }
    
    func updateUIView(_ uiView: UIView, context: Context) {
        // Update frame if size changes
        if let playerLayer = context.coordinator.playerLayer {
            playerLayer.frame = CGRect(x: 0, y: 0, width: size, height: size)
        }
        if let imageView = context.coordinator.placeholderImageView {
            imageView.frame = CGRect(x: 0, y: 0, width: size, height: size)
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
    
    class Coordinator: NSObject {
        var playerLayer: AVPlayerLayer?
        var containerView: UIView?
        var placeholderImageView: UIImageView?
        var player: AVPlayer?
        var timeObserver: Any?
        var currentPosition: CMTime = .zero
        var videoDuration: CMTime = .zero
        var segmentStartTime: CMTime = .zero
        var isSeeking = false
        var randomSeed: UInt64 = 0
        var assetIdentifier: String = ""
        var wasPlayingBeforeBackground = false
        var placeholderLoaded = false
        
        func loadPlaceholderThumbnail(assetIdentifier: String, size: CGFloat) {
            let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
            guard let asset = fetchResult.firstObject else { return }
            
            // Generate thumbnail from 60th second (or start if video is shorter)
            let targetTime = min(60.0, asset.duration)
            let time = CMTime(seconds: targetTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
            
            let videoOptions = PHVideoRequestOptions()
            videoOptions.isNetworkAccessAllowed = false
            videoOptions.deliveryMode = .fastFormat
            
            PHImageManager.default().requestAVAsset(
                forVideo: asset,
                options: videoOptions
            ) { [weak self] avAsset, _, _ in
                guard let self = self,
                      let urlAsset = avAsset as? AVURLAsset else {
                    // Fallback: try to get a simple thumbnail from Photos
                    DispatchQueue.main.async {
                        self?.loadFallbackThumbnail(asset: asset, size: size)
                    }
                    return
                }
                
                // Generate image from 60th second
                let imageGenerator = AVAssetImageGenerator(asset: urlAsset)
                imageGenerator.appliesPreferredTrackTransform = true
                imageGenerator.requestedTimeToleranceAfter = .zero
                imageGenerator.requestedTimeToleranceBefore = .zero
                imageGenerator.maximumSize = CGSize(width: size * 2, height: size * 2)
                
                Task {
                    do {
                        let cgImage = try await imageGenerator.image(at: time).image
                        let thumbnail = UIImage(cgImage: cgImage)
                        
                        // Apply blur effect
                        let blurredThumbnail = await self.applyBlur(to: thumbnail)
                        
                        await MainActor.run {
                            self.placeholderImageView?.image = blurredThumbnail
                            self.placeholderLoaded = true
                        }
                    } catch {
                        print("Failed to generate placeholder thumbnail: \(error)")
                        // Fallback: try to get a simple thumbnail from Photos
                        await MainActor.run {
                            self.loadFallbackThumbnail(asset: asset, size: size)
                        }
                    }
                }
            }
        }
        
        func loadFallbackThumbnail(asset: PHAsset, size: CGFloat) {
            let options = PHImageRequestOptions()
            options.isSynchronous = false
            options.deliveryMode = .opportunistic
            options.isNetworkAccessAllowed = false
            options.resizeMode = .fast
            
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: size * 2, height: size * 2),
                contentMode: .aspectFill,
                options: options
            ) { [weak self] image, _ in
                guard let self = self, let image = image else { return }
                
                Task {
                    let blurredImage = await self.applyBlur(to: image)
                    await MainActor.run {
                        self.placeholderImageView?.image = blurredImage
                        self.placeholderLoaded = true
                    }
                }
            }
        }
        
        func applyBlur(to image: UIImage) async -> UIImage {
            return await Task.detached {
                guard let ciImage = CIImage(image: image) else { return image }
                
                let filter = CIFilter(name: "CIGaussianBlur")
                filter?.setValue(ciImage, forKey: kCIInputImageKey)
                filter?.setValue(10.0, forKey: kCIInputRadiusKey)
                
                guard let outputImage = filter?.outputImage else { return image }
                
                let context = CIContext()
                guard let cgImage = context.createCGImage(outputImage, from: ciImage.extent) else {
                    return image
                }
                
                return UIImage(cgImage: cgImage)
            }.value
        }
        
        func loadAndPlayVideo(assetIdentifier: String) {
            self.assetIdentifier = assetIdentifier
            
            // First, check if cached preview exists
            if VideoPreviewCache.shared.hasPreview(for: assetIdentifier) {
                let previewURL = VideoPreviewCache.shared.previewURL(for: assetIdentifier)
                DispatchQueue.main.async {
                    self.loadPreviewVideo(url: previewURL)
                }
                return
            }
            
            // No preview exists, load full video and generate preview in background
            let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
            guard let asset = fetchResult.firstObject else { return }
            
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = false // Only local videos
            options.deliveryMode = .fastFormat
            
            PHImageManager.default().requestAVAsset(
                forVideo: asset,
                options: options
            ) { [weak self] avAsset, _, _ in
                guard let self = self,
                      let urlAsset = avAsset as? AVURLAsset else {
                    return
                }
                
                DispatchQueue.main.async {
                    // Load full video for now
                    self.loadPreviewVideo(url: urlAsset.url)
                }
                
                // Generate preview in background for next time
                Task {
                    await self.generatePreviewVideo(asset: urlAsset, identifier: assetIdentifier)
                }
            }
        }
        
        func loadPreviewVideo(url: URL) {
            // Create player
            let player = AVPlayer(url: url)
            player.isMuted = true // Mute audio
            player.actionAtItemEnd = .none // We'll handle looping manually
            
            // Set player to layer
            self.player = player
            self.playerLayer?.player = player
            
            // Wait for player item to be ready to get duration
            if let playerItem = player.currentItem {
                // Check when status changes
                playerItem.addObserver(self, forKeyPath: "status", options: [.new], context: nil)
                
                // Also check when duration becomes available
                playerItem.addObserver(self, forKeyPath: "duration", options: [.new], context: nil)
            }
            
            // Set initial opacity (will fade in when ready)
            self.playerLayer?.opacity = 0.0
            
            // Set up app lifecycle observers
            self.setupAppLifecycleObservers()
            
            // Start playing (will fade in when ready)
            player.play()
        }
        
        func generatePreviewVideo(asset: AVURLAsset, identifier: String) async {
            // Generate preview: 3 seconds at random time, 3 seconds at another random time, loop
            do {
                let tracks = try await asset.loadTracks(withMediaType: .video)
                guard let videoTrack = tracks.first else {
                    return
                }
                
                let duration = try await asset.load(.duration)
                guard duration.seconds > 6 else {
                    return // Video too short, skip preview generation
                }
                
                // Pick two random 3-second segments
                let maxStart1 = max(0, duration.seconds - 3)
                let start1 = Double.random(in: 0...maxStart1)
                let timeRange1 = CMTimeRange(
                    start: CMTime(seconds: start1, preferredTimescale: 600),
                    duration: CMTime(seconds: 3.0, preferredTimescale: 600)
                )
                
                let maxStart2 = max(0, duration.seconds - 3)
                let start2 = Double.random(in: 0...maxStart2)
                let timeRange2 = CMTimeRange(
                    start: CMTime(seconds: start2, preferredTimescale: 600),
                    duration: CMTime(seconds: 3.0, preferredTimescale: 600)
                )
                
                // Create composition with both segments
                let composition = AVMutableComposition()
                guard let compositionVideoTrack = composition.addMutableTrack(
                    withMediaType: .video,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) else {
                    return
                }
                
                // Insert first 3-second segment
                try compositionVideoTrack.insertTimeRange(timeRange1, of: videoTrack, at: .zero)
                
                // Insert second 3-second segment after first
                let secondStart = CMTime(seconds: 3.0, preferredTimescale: 600)
                try compositionVideoTrack.insertTimeRange(timeRange2, of: videoTrack, at: secondStart)
                
                // Match the natural transform of the video track
                let preferredTransform = try await videoTrack.load(.preferredTransform)
                compositionVideoTrack.preferredTransform = preferredTransform
                
                // Export the preview
                let exportURL = VideoPreviewCache.shared.previewURL(for: identifier)
                
                // Remove existing file if it exists
                try? FileManager.default.removeItem(at: exportURL)
                
                guard let exportSession = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetLowQuality) else {
                    return
                }
                
                exportSession.outputURL = exportURL
                exportSession.outputFileType = .mp4
                exportSession.shouldOptimizeForNetworkUse = true
                
                await exportSession.export()
                
                if exportSession.status == .completed {
                    print("Preview generated successfully for: \(identifier)")
                } else {
                    print("Preview generation failed: \(exportSession.error?.localizedDescription ?? "unknown")")
                }
            } catch {
                print("Failed to generate preview: \(error)")
            }
        }
        
        func setupAppLifecycleObservers() {
            // Observe when app goes to background (phone locks)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleWillResignActive),
                name: UIApplication.willResignActiveNotification,
                object: nil
            )
            
            // Observe when app comes to foreground (phone unlocks)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleDidBecomeActive),
                name: UIApplication.didBecomeActiveNotification,
                object: nil
            )
        }
        
        @objc func handleWillResignActive() {
            // Pause player when phone locks
            guard let player = player else { return }
            wasPlayingBeforeBackground = (player.rate > 0)
            if wasPlayingBeforeBackground {
                player.pause()
            }
        }
        
        @objc func handleDidBecomeActive() {
            // Resume player when phone unlocks and app is viewed
            guard let player = player, wasPlayingBeforeBackground else { return }
            player.play()
        }
        
        @objc func loopPreview() {
            // Loop the preview video
            player?.seek(to: .zero) { [weak self] completed in
                if completed {
                    self?.player?.play()
                }
            }
        }
        
        override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey : Any]?, context: UnsafeMutableRawPointer?) {
            if keyPath == "status" {
                if let playerItem = object as? AVPlayerItem, playerItem.status == .readyToPlay {
                    setupVideoOverview()
                }
            } else if keyPath == "duration" {
                if let playerItem = object as? AVPlayerItem, playerItem.duration.isValid && !playerItem.duration.isIndefinite {
                    setupVideoOverview()
                }
            }
        }
        
        func setupVideoOverview() {
            guard let player = player,
                  let playerItem = player.currentItem else { return }
            
            // Get video duration
            let duration = playerItem.duration
            guard duration.isValid && !duration.isIndefinite else { return }
            
            // Only setup once
            guard videoDuration == .zero else { return }
            
            videoDuration = duration
            
            // Check if this is a cached preview (6 seconds) or full video
            let isPreview = VideoPreviewCache.shared.hasPreview(for: assetIdentifier)
            
            if isPreview {
                // Preview video - just loop from start, no seeking needed
                // Set up loop notification
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(loopPreview),
                    name: .AVPlayerItemDidPlayToEndTime,
                    object: playerItem
                )
                
                player.seek(to: .zero) { [weak self] _ in
                    guard let self = self else { return }
                    
                    // Fade in video player and fade out placeholder
                    UIView.animate(withDuration: 0.5) {
                        self.playerLayer?.opacity = 1.0
                        self.placeholderImageView?.alpha = 0.0
                    } completion: { _ in
                        self.placeholderImageView?.isHidden = true
                    }
                }
            } else {
                // Full video - use random segment logic
                // Initialize random seed based on asset identifier (handle negative hashValue)
                randomSeed = UInt64(bitPattern: Int64(assetIdentifier.hashValue))
                
                // Start with a random 5-second segment
                let randomStartTime = generateRandomStartTime()
                segmentStartTime = randomStartTime
                currentPosition = randomStartTime
                
                player.seek(to: randomStartTime) { [weak self] _ in
                    guard let self = self else { return }
                    // Set up time observer to track 5-second segments
                    let interval = CMTime(seconds: 0.1, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
                    self.timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                        self?.checkAndSkip(time)
                    }
                    
                    // Fade in video player and fade out placeholder
                    UIView.animate(withDuration: 0.5) {
                        self.playerLayer?.opacity = 1.0
                        self.placeholderImageView?.alpha = 0.0
                    } completion: { _ in
                        self.placeholderImageView?.isHidden = true
                    }
                }
            }
        }
        
        func generateRandomStartTime() -> CMTime {
            guard videoDuration != .zero else { return .zero }
            
            let durationSeconds = videoDuration.seconds
            let fiveSeconds = 5.0
            
            // Ensure we can fit a 5-second segment
            guard durationSeconds > fiveSeconds else { return .zero }
            
            // Generate random start time (ensuring 5 seconds fit)
            let maxStartTime = durationSeconds - fiveSeconds
            let randomStart = Double.random(in: 0...maxStartTime)
            
            return CMTime(seconds: randomStart, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        }
        
        func generateNextRandomStartTime(from currentTime: CMTime) -> CMTime {
            guard videoDuration != .zero else { return .zero }
            
            let durationSeconds = videoDuration.seconds
            let fiveSeconds = 5.0
            let currentSeconds = currentTime.seconds
            
            // Ensure we can fit a 5-second segment
            guard durationSeconds > fiveSeconds else { return .zero }
            
            // Progress a random amount from current position (between 5-30 seconds forward)
            let randomProgress = Double.random(in: 5...30)
            var nextStartTime = currentSeconds + randomProgress
            
            // If we've gone past the end, loop back to beginning with a random moment
            if nextStartTime + fiveSeconds > durationSeconds {
                // Start from beginning with a random moment
                let maxStartTime = durationSeconds - fiveSeconds
                nextStartTime = Double.random(in: 0...maxStartTime)
            }
            
            // Ensure we can fit 5 seconds
            nextStartTime = min(nextStartTime, durationSeconds - fiveSeconds)
            
            return CMTime(seconds: nextStartTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        }
        
        func checkAndSkip(_ currentTime: CMTime) {
            guard let player = player,
                  !isSeeking,
                  videoDuration != .zero else { return }
            
            // Calculate how long we've been playing from segment start
            let elapsed = CMTimeSubtract(currentTime, segmentStartTime)
            let fiveSeconds = CMTime(seconds: 5.0, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
            
            // Check if we've played 5 seconds from segment start
            if CMTimeCompare(elapsed, fiveSeconds) >= 0 {
                // Progress a random amount from current position
                let nextStartTime = generateNextRandomStartTime(from: currentTime)
                segmentStartTime = nextStartTime
                currentPosition = nextStartTime
                isSeeking = true
                
                // Fade out, seek, fade in
                UIView.animate(withDuration: 0.3, animations: {
                    self.playerLayer?.opacity = 0.0
                }) { _ in
                    player.seek(to: nextStartTime) { completed in
                        if completed {
                            self.isSeeking = false
                            UIView.animate(withDuration: 0.3) {
                                self.playerLayer?.opacity = 1.0
                            }
                        }
                    }
                }
            }
        }
        
        deinit {
            if let timeObserver = timeObserver {
                player?.removeTimeObserver(timeObserver)
            }
            if let playerItem = player?.currentItem {
                playerItem.removeObserver(self, forKeyPath: "status")
                playerItem.removeObserver(self, forKeyPath: "duration")
            }
            NotificationCenter.default.removeObserver(self)
            player?.pause()
        }
    }
}

