//
//  VideoPlayerView.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI
import PhotosUI
import AVKit
import Photos
import AVFoundation
import MediaPlayer

// Shared player manager to ensure only one video plays at a time
class VideoPlayerManager {
    static let shared = VideoPlayerManager()
    
    private var currentPlayer: AVPlayer?
    
    private init() {}
    
    func setCurrentPlayer(_ player: AVPlayer?) {
        // Stop previous player if exists
        if let previousPlayer = currentPlayer, previousPlayer !== player {
            previousPlayer.pause()
            previousPlayer.replaceCurrentItem(with: nil)
        }
        currentPlayer = player
    }
    
    func stopCurrentPlayer() {
        currentPlayer?.pause()
        currentPlayer?.replaceCurrentItem(with: nil)
        currentPlayer = nil
    }
}

struct VideoPlayerView: View {
    @StateObject private var viewModel = VideoPlayerViewModel()
    @State private var selectedVideo: VideoItem?
    @State private var showVideoPicker = false
    @State private var showPlusButton = true
    @State private var isDismissing = false
    @Namespace private var videoNamespace

    @Binding var shouldRestorePlayback: Bool
    @Binding var restoredState: PlaybackState?

    init(shouldRestorePlayback: Binding<Bool> = .constant(false), restoredState: Binding<PlaybackState?> = .constant(nil)) {
        self._shouldRestorePlayback = shouldRestorePlayback
        self._restoredState = restoredState
    }

    var body: some View {
        NavigationStack {
            VStack {
                if viewModel.videos.isEmpty && !viewModel.isLoading {
                    // Only show "no videos" screen if we're not loading AND there are no videos
                    VStack(spacing: 20) {
                        Image(systemName: "video.badge.plus")
                            .font(.system(size: 60))
                            .foregroundColor(.gray)
                        Text("No videos selected")
                            .font(.title2)
                            .foregroundColor(.gray)
                        Text("Tap the button below to select videos from your photo library")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.isLoading && viewModel.videos.isEmpty {
                    // Show loading indicator while videos are being loaded
                    ProgressView()
                        .scaleEffect(1.5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GeometryReader { geometry in
                        let screenWidth = geometry.size.width
                        let screenHeight = geometry.size.height
                        let padding: CGFloat = 12
                        let spacing: CGFloat = 6
                        let itemHeight = screenHeight * 0.15 // 15% of screen height
                        let totalPadding = padding * 2 + spacing
                        let itemWidth = (screenWidth - totalPadding) / 2

                        ScrollView {
                            LazyVGrid(columns: [
                                GridItem(.flexible(), spacing: spacing),
                                GridItem(.flexible(), spacing: spacing)
                            ], spacing: spacing) {
                                ForEach(viewModel.videos) { video in
                                    VideoThumbnailView(
                                        video: video,
                                        width: itemWidth,
                                        height: itemHeight
                                    ) {
                                        selectedVideo = video
                                        // Hide plus button after fade-in animation completes
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                            showPlusButton = false
                                        }
                                    }
                                    .id(video.id)
                                }
                            }
                            .padding(padding)
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
            }
            .background(Color.clear)
            .toolbar {
                if showPlusButton || isDismissing {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            showVideoPicker = true
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.title2)
                        }
                    }
                }
            }
            .overlay {
                // Expanded video player overlay - covers everything including navigation bar
                if let selectedVideo = selectedVideo {
                    VideoPlayerExpandedView(
                        video: selectedVideo,
                        allVideos: viewModel.videos,
                        namespace: videoNamespace,
                        isDismissing: $isDismissing,
                        onDismiss: {
                            self.selectedVideo = nil
                            self.isDismissing = false
                            // Show plus button immediately when dismissed
                            self.showPlusButton = true
                        },
                        onVideoEnd: { currentVideo in
                            // Find current video index
                            if let currentIndex = viewModel.videos.firstIndex(where: { $0.id == currentVideo.id }) {
                                // Get next video index (loop back to start if last)
                                let nextIndex = (currentIndex + 1) % viewModel.videos.count
                                self.selectedVideo = viewModel.videos[nextIndex]
                                // Hide plus button after fade-in animation completes
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                    self.showPlusButton = false
                                }
                            }
                        }
                    )
                    .transition(.opacity)
                    .zIndex(1000) // Ensure it's on top of everything
                }
            }
            .sheet(isPresented: $showVideoPicker) {
                CustomVideoPickerView(selectedVideos: $viewModel.videos)
            }
            .onChange(of: selectedVideo) { oldValue, newValue in
                // When a new video is selected, stop any currently playing video
                // But don't stop if it's the same video (e.g., when looping back)
                if let newValue = newValue, let oldValue = oldValue, newValue.id != oldValue.id {
                    // A different video was selected while another was playing
                    VideoPlayerManager.shared.stopCurrentPlayer()
                }
            }
            .onChange(of: viewModel.videos) { oldValue, newValue in
                // When videos are loaded, check if we should restore playback
                if shouldRestorePlayback, let state = restoredState, state.source == .video {
                    restoreVideoPlayback(state: state)
                }
            }
        }
    }

    private func restoreVideoPlayback(state: PlaybackState) {
        // Find the video with the matching asset identifier
        guard let video = viewModel.videos.first(where: { $0.assetIdentifier == state.identifier }) else {
            print("⚠️ Could not find video with identifier: \(state.identifier)")
            shouldRestorePlayback = false
            return
        }

        print("✅ Restoring video playback: \(video.name) at \(state.position)s")

        // Select the video to start playback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.selectedVideo = video
            self.shouldRestorePlayback = false

            // The VideoPlayerExpandedView will seek to the position when it appears
        }
    }
}

// ShimmerView struct removed - no longer using gradients

struct VideoThumbnailView: View {
    let video: VideoItem
    let width: CGFloat
    let height: CGFloat
    let onTap: () -> Void
    @State private var shouldLoadVideoPreview = false
    
    var body: some View {
        Button(action: onTap) {
            ZStack {
                // Show static thumbnail first (immediate display)
                if let thumbnail = video.thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width, height: height)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    // Simple gray placeholder while loading (no gradients)
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: width, height: height)
                }
                
                // Overlay video preview on top when ready (if assetIdentifier is available)
                // Only load video preview when item appears on screen (lazy loading)
                if shouldLoadVideoPreview, let assetIdentifier = video.assetIdentifier ?? (video.url.scheme == "placeholder" ? video.id : nil) {
                    VideoPlayerThumbnailView(
                        assetIdentifier: assetIdentifier,
                        size: CGSize(width: width, height: height)
                    )
                    .allowsHitTesting(false)
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                
                // Duration overlay in bottom right
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(formatDuration(video.duration))
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.white)
                            .padding(4)
                            .background(Color.black.opacity(0.6))
                            .cornerRadius(4)
                            .padding(4)
                    }
                }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .onAppear {
                // Load video preview when item appears (no delay for better UX)
                shouldLoadVideoPreview = true
            }
            .onDisappear {
                // Stop loading video preview when item disappears to save resources
                shouldLoadVideoPreview = false
            }
        }
        .buttonStyle(PlainButtonStyle())
    }
    
    private func formatDuration(_ duration: TimeInterval) -> String {
        // Round to nearest minute
        let roundedMinutes = Int(round(duration / 60.0))
        let hours = roundedMinutes / 60
        let minutes = roundedMinutes % 60
        
        if hours > 0 {
            return String(format: "%dh %dm", hours, minutes)
        } else {
            return String(format: "%dm", minutes)
        }
    }
}

// Custom video player view using AVPlayerLayer
struct CustomVideoPlayerView: UIViewRepresentable {
    let player: AVPlayer
    
    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.backgroundColor = .clear
        view.player = player
        return view
    }
    
    func updateUIView(_ uiView: PlayerView, context: Context) {
        uiView.player = player
    }
    
    class PlayerView: UIView {
        var playerLayer: AVPlayerLayer?
        var maskLayer: CAShapeLayer?
        var player: AVPlayer? {
            didSet {
                if let player = player {
                    if playerLayer == nil {
                        let layer = AVPlayerLayer(player: player)
                        layer.videoGravity = .resizeAspect
                        self.layer.addSublayer(layer)
                        playerLayer = layer
                        
                        // Create mask layer for rounded corners
                        let mask = CAShapeLayer()
                        mask.fillRule = .evenOdd
                        layer.mask = mask
                        maskLayer = mask
                    } else {
                        playerLayer?.player = player
                    }
                }
            }
        }
        
        override func layoutSubviews() {
            super.layoutSubviews()
            playerLayer?.frame = bounds
            
            // Update mask with rounded corners
            if let mask = maskLayer {
                let path = UIBezierPath(roundedRect: bounds, cornerRadius: 12)
                mask.path = path.cgPath
            }
            
            // Apply rounded corners to the view layer as well
            layer.cornerRadius = 12
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
        }
    }
}

// Blurred background video view
struct BlurredBackgroundVideoView: UIViewRepresentable {
    let player: AVPlayer
    
    func makeUIView(context: Context) -> BlurredPlayerView {
        let view = BlurredPlayerView()
        view.player = player
        return view
    }
    
    func updateUIView(_ uiView: BlurredPlayerView, context: Context) {
        uiView.player = player
    }
    
    class BlurredPlayerView: UIView {
        var playerLayer: AVPlayerLayer?
        var blurEffectView: UIVisualEffectView?
        var player: AVPlayer? {
            didSet {
                if let player = player {
                    if playerLayer == nil {
                        // Create player layer
                        let layer = AVPlayerLayer(player: player)
                        layer.videoGravity = .resizeAspectFill // Zoom in effect
                        self.layer.addSublayer(layer)
                        playerLayer = layer
                        
                        // Create blur effect
                        let blurEffect = UIBlurEffect(style: .dark)
                        let blurView = UIVisualEffectView(effect: blurEffect)
                        blurView.frame = bounds
                        blurView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                        addSubview(blurView)
                        blurEffectView = blurView
                    } else {
                        playerLayer?.player = player
                    }
                }
            }
        }
        
        override func layoutSubviews() {
            super.layoutSubviews()
            // Scale up the video layer for zoom effect (1.5x zoom)
            let scale: CGFloat = 1.5
            let scaledWidth = bounds.width * scale
            let scaledHeight = bounds.height * scale
            let x = (bounds.width - scaledWidth) / 2
            let y = (bounds.height - scaledHeight) / 2
            playerLayer?.frame = CGRect(x: x, y: y, width: scaledWidth, height: scaledHeight)
            blurEffectView?.frame = bounds
        }
    }
}

struct VideoPlayerExpandedView: View {
    let video: VideoItem
    let allVideos: [VideoItem]
    let namespace: Namespace.ID
    @Binding var isDismissing: Bool
    let onDismiss: () -> Void
    let onVideoEnd: (VideoItem) -> Void
    @State private var player: AVPlayer?
    @State private var playerItem: AVPlayerItem?
    @State private var timeObserver: Any?
    @State private var observer: PlayerObserver?
    @State private var observerAdded = false
    @State private var rateObserver: NSKeyValueObservation?
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isDragging = false
    @State private var isSeeking = false
    @State private var wasPlayingBeforeBackground = false
    @State private var userPausedFromLockScreen = false
    @State private var userIntentionallyPaused = false // Track explicit user pause to prevent auto-resume conflicts
    @State private var keepAliveTimer: Timer?
    @State private var thumbnailUpdateTimer: Timer?
    @State private var currentThumbnail: UIImage?
    @State private var playerOpacity: Double = 0
    @State private var isInterrupted = false
    @State private var shouldAutoPlayNext = false
    @State private var loadingError: String?
    @State private var isLoadingVideo = true

    // Bookmark state
    @StateObject private var bookmarkManager = BookmarkManager.shared
    @State private var isBookmarked = false
    @State private var hideBookmarkControlsOnRestore = false

    // Computed property for asset identifier
    private var assetIdentifier: String {
        video.assetIdentifier ?? video.id
    }

    // Static variable to track if next video should auto-play (shared across view instances)
    private static var shouldAutoPlayNextVideo = false

    // Computed property to determine if device is in landscape orientation
    private func isLandscape(geometry: GeometryProxy) -> Bool {
        geometry.size.width > geometry.size.height
    }

    class PlayerObserver: NSObject {
        var onStatusChange: (() -> Void)?
        
        override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey : Any]?, context: UnsafeMutableRawPointer?) {
            if keyPath == "status" {
                onStatusChange?()
            }
        }
    }
    
    var body: some View {
        GeometryReader { screenGeometry in
            ZStack {
                // Blurred background
                if let player = player {
                    BlurredBackgroundVideoView(player: player)
                        .ignoresSafeArea()
                } else {
                    // Fallback blur background
                    Color.black
                        .ignoresSafeArea()
                }
                
                // Video player and controls - conditional layout based on orientation
                if isLandscape(geometry: screenGeometry) {
                    // LANDSCAPE LAYOUT: HStack with video on left, controls on right
                    HStack(spacing: 0) {
                        // Left side: Video player (70% width)
                        ZStack {
                            if let player = player {
                                CustomVideoPlayerView(player: player)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .ignoresSafeArea()
                            } else if let error = loadingError {
                                VStack(spacing: 16) {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.system(size: 48))
                                        .foregroundColor(.white)
                                    Text(error)
                                        .foregroundColor(.white)
                                        .multilineTextAlignment(.center)
                                    Button("Retry") {
                                        loadingError = nil
                                        isLoadingVideo = true
                                        setupPlayer()
                                    }
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(Color.white.opacity(0.2))
                                    .cornerRadius(8)
                                }
                                .padding()
                            } else if isLoadingVideo {
                                ProgressView()
                                    .tint(.white)
                            }
                        }
                        .frame(width: screenGeometry.size.width * 0.70)

                        // Right side: Controls column (30% width)
                        VStack(spacing: 0) {
                            // Bookmark controls - hide on auto-restore
                            if !hideBookmarkControlsOnRestore {
                                BookmarkControls(
                                    videoIdentifier: assetIdentifier,
                                    currentTime: currentTime,
                                    isBookmarked: isBookmarked,
                                    hasNextBookmark: bookmarkManager.nextBookmark(videoIdentifier: assetIdentifier, afterTimestamp: currentTime) != nil,
                                    hasPreviousBookmark: bookmarkManager.previousBookmark(videoIdentifier: assetIdentifier, beforeTimestamp: currentTime) != nil,
                                    onToggleBookmark: {
                                        toggleBookmark()
                                    },
                                    onPreviousBookmark: {
                                        navigateToPreviousBookmark()
                                    },
                                    onNextBookmark: {
                                        navigateToNextBookmark()
                                    }
                                )
                                .padding(.top, 20)
                                .padding(.bottom, 12)
                            }

                            // Synchronized scrubbers - bookmarks and intervals (vertical orientation)
                            SynchronizedScrubbersView(
                                assetIdentifier: assetIdentifier,
                                duration: duration,
                                currentTime: $currentTime,
                                bookmarks: bookmarkManager.bookmarks(for: assetIdentifier),
                                onThumbnailTap: { timestamp in
                                    isSeeking = true
                                    currentTime = timestamp
                                    seekToTime(timestamp)
                                },
                                onDeleteBookmark: { bookmark in
                                    bookmarkManager.removeBookmark(bookmark)
                                    updateBookmarkState()
                                }
                            )

                            Spacer()

                            // Controls: Play/Pause and Skip buttons
                            VStack(spacing: 12) {
                                // Play/Pause button
                                Button(action: {
                                    togglePlayPause()
                                }) {
                                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 24, weight: .semibold))
                                        .foregroundColor(.white)
                                        .frame(width: 56, height: 56)
                                        .background(
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                    .fill(.ultraThinMaterial)

                                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                    .stroke(
                                                        LinearGradient(
                                                            gradient: Gradient(colors: [
                                                                Color.white.opacity(0.3),
                                                                Color.white.opacity(0.1)
                                                            ]),
                                                            startPoint: .topLeading,
                                                            endPoint: .bottomTrailing
                                                        ),
                                                        lineWidth: 1
                                                    )
                                            }
                                        )
                                }

                                // Skip buttons in vertical stack
                                VStack(spacing: 8) {
                                    // 1m button
                                    Button(action: {
                                        skipForward(minutes: 1)
                                    }) {
                                        HStack(spacing: 6) {
                                            Image(systemName: "forward.fill")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(.white)
                                            Text("1m")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundColor(.white)
                                        }
                                        .frame(width: 56, height: 44)
                                        .background(
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .fill(.ultraThinMaterial)

                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(
                                                        LinearGradient(
                                                            gradient: Gradient(colors: [
                                                                Color.white.opacity(0.3),
                                                                Color.white.opacity(0.1)
                                                            ]),
                                                            startPoint: .topLeading,
                                                            endPoint: .bottomTrailing
                                                        ),
                                                        lineWidth: 1
                                                    )
                                            }
                                        )
                                    }

                                    // 15m button
                                    Button(action: {
                                        skipForward(minutes: 15)
                                    }) {
                                        HStack(spacing: 6) {
                                            Image(systemName: "forward.fill")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(.white)
                                            Text("15m")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundColor(.white)
                                        }
                                        .frame(width: 56, height: 44)
                                        .background(
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .fill(.ultraThinMaterial)

                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(
                                                        LinearGradient(
                                                            gradient: Gradient(colors: [
                                                                Color.white.opacity(0.3),
                                                                Color.white.opacity(0.1)
                                                            ]),
                                                            startPoint: .topLeading,
                                                            endPoint: .bottomTrailing
                                                        ),
                                                        lineWidth: 1
                                                    )
                                            }
                                        )
                                    }

                                    // 30m button
                                    Button(action: {
                                        skipForward(minutes: 30)
                                    }) {
                                        HStack(spacing: 6) {
                                            Image(systemName: "forward.fill")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundColor(.white)
                                            Text("30m")
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundColor(.white)
                                        }
                                        .frame(width: 56, height: 44)
                                        .background(
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .fill(.ultraThinMaterial)

                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(
                                                        LinearGradient(
                                                            gradient: Gradient(colors: [
                                                                Color.white.opacity(0.3),
                                                                Color.white.opacity(0.1)
                                                            ]),
                                                            startPoint: .topLeading,
                                                            endPoint: .bottomTrailing
                                                        ),
                                                        lineWidth: 1
                                                    )
                                            }
                                        )
                                    }
                                }
                            }
                            .padding(.bottom, 20)
                        }
                        .frame(width: screenGeometry.size.width * 0.30)
                        .padding(.horizontal, 12)
                    }
                } else {
                    // PORTRAIT LAYOUT: Original VStack layout
                    VStack(spacing: 0) {
                        // Video player container
                        ZStack {
                            if let player = player {
                                CustomVideoPlayerView(player: player)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .ignoresSafeArea()
                            } else if let error = loadingError {
                                VStack(spacing: 16) {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.system(size: 48))
                                        .foregroundColor(.white)
                                    Text(error)
                                        .foregroundColor(.white)
                                        .multilineTextAlignment(.center)
                                    Button("Retry") {
                                        loadingError = nil
                                        isLoadingVideo = true
                                        setupPlayer()
                                    }
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(Color.white.opacity(0.2))
                                    .cornerRadius(8)
                                }
                                .padding()
                            } else if isLoadingVideo {
                                ProgressView()
                                    .tint(.white)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                        Spacer()

                        // Controls section at the bottom
                        VStack(spacing: 0) {
                        /*
                        // Custom scrubber - temporarily hidden
                        VStack(spacing: 0) {
                            // Scrubber slider
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    // Background track with rounded ends
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(Color.white.opacity(0.3))
                                        .frame(height: 8)
                                    
                                    // Progress track with rounded ends - animates with circle
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(Color.white)
                                        .frame(width: duration > 0 ? geometry.size.width * CGFloat(currentTime / duration) : 0, height: 8)
                                        .animation(isDragging || isSeeking ? nil : .easeOut(duration: 0.2), value: currentTime)
                                    
                                    // Notches for every 15 minutes (skip the start)
                                    if duration > 0 {
                                        ForEach(1..<Int(duration / 900) + 1, id: \.self) { notchIndex in
                                            let notchTime = Double(notchIndex * 900) // 15 minutes = 900 seconds
                                            if notchTime <= duration {
                                                Rectangle()
                                                    .fill(Color.white.opacity(0.35))
                                                    .frame(width: 2, height: 8)
                                                    .offset(x: geometry.size.width * CGFloat(notchTime / duration) - 1, y: 0)
                                            }
                                        }
                                    }
                                    
                                    // Slider thumb - big obvious circle
                                    ZStack {
                                        Circle()
                                            .fill(Color.white)
                                            .frame(width: 32, height: 32)
                                            .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 2)
                                    }
                                    .frame(width: 48, height: 48)
                                    .contentShape(Circle())
                                    .offset(x: duration > 0 ? geometry.size.width * CGFloat(currentTime / duration) - 24 : -24)
                                    .animation(isDragging || isSeeking ? nil : .easeOut(duration: 0.2), value: currentTime)
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { value in
                                                isDragging = true
                                                isSeeking = true
                                                let newValue = max(0, min(1, Double(value.location.x / geometry.size.width)))
                                                currentTime = newValue * duration
                                            }
                                            .onEnded { value in
                                                let newValue = max(0, min(1, Double(value.location.x / geometry.size.width)))
                                                currentTime = newValue * duration
                                                seekToTime(currentTime)
                                            }
                                    )
                                    .onTapGesture { location in
                                        isSeeking = true
                                        let newValue = max(0, min(1, Double(location.x / geometry.size.width)))
                                        currentTime = newValue * duration
                                        seekToTime(currentTime)
                                    }
                                }
                            }
                            .frame(height: 44)
                            .padding(.horizontal, 20)
                        }
                        .padding(.bottom, 12)
                        */

                        // Bookmark controls - hide on auto-restore
                        if !hideBookmarkControlsOnRestore {
                            BookmarkControls(
                                videoIdentifier: assetIdentifier,
                                currentTime: currentTime,
                                isBookmarked: isBookmarked,
                                hasNextBookmark: bookmarkManager.nextBookmark(videoIdentifier: assetIdentifier, afterTimestamp: currentTime) != nil,
                                hasPreviousBookmark: bookmarkManager.previousBookmark(videoIdentifier: assetIdentifier, beforeTimestamp: currentTime) != nil,
                                onToggleBookmark: {
                                    toggleBookmark()
                                },
                                onPreviousBookmark: {
                                    navigateToPreviousBookmark()
                                },
                                onNextBookmark: {
                                    navigateToNextBookmark()
                                }
                            )
                            .padding(.bottom, 12)
                        }

                        // Synchronized scrubbers - bookmarks and intervals
                        SynchronizedScrubbersView(
                            assetIdentifier: assetIdentifier,
                            duration: duration,
                            currentTime: $currentTime,
                            bookmarks: bookmarkManager.bookmarks(for: assetIdentifier),
                            onThumbnailTap: { timestamp in
                                isSeeking = true
                                currentTime = timestamp
                                seekToTime(timestamp)
                            },
                            onDeleteBookmark: { bookmark in
                                bookmarkManager.removeBookmark(bookmark)
                                updateBookmarkState()
                            }
                        )

                        // Controls: Play/Pause and Skip buttons
                        HStack(spacing: 20) {
                            // Play/Pause button
                            Button(action: {
                                togglePlayPause()
                            }) {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 32, weight: .semibold))
                                    .foregroundColor(.white)
                                    .frame(width: 64, height: 64)
                                    .background(
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .fill(.ultraThinMaterial)
                                            
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .stroke(
                                                    LinearGradient(
                                                        gradient: Gradient(colors: [
                                                            Color.white.opacity(0.3),
                                                            Color.white.opacity(0.1)
                                                        ]),
                                                        startPoint: .topLeading,
                                                        endPoint: .bottomTrailing
                                                    ),
                                                    lineWidth: 1
                                                )
                                        }
                                    )
                            }
                            
                            // 1m button
                            Button(action: {
                                skipForward(minutes: 1)
                            }) {
                                VStack(spacing: 4) {
                                    Image(systemName: "forward.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("1m")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .frame(width: 64, height: 64)
                                .background(
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .fill(.ultraThinMaterial)
                                        
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .stroke(
                                                LinearGradient(
                                                    gradient: Gradient(colors: [
                                                        Color.white.opacity(0.3),
                                                        Color.white.opacity(0.1)
                                                    ]),
                                                    startPoint: .topLeading,
                                                    endPoint: .bottomTrailing
                                                ),
                                                lineWidth: 1
                                            )
                                    }
                                )
                            }
                            
                            // 15m button
                            Button(action: {
                                skipForward(minutes: 15)
                            }) {
                                VStack(spacing: 4) {
                                    Image(systemName: "forward.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("15m")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .frame(width: 64, height: 64)
                                .background(
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .fill(.ultraThinMaterial)
                                        
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .stroke(
                                                LinearGradient(
                                                    gradient: Gradient(colors: [
                                                        Color.white.opacity(0.3),
                                                        Color.white.opacity(0.1)
                                                    ]),
                                                    startPoint: .topLeading,
                                                    endPoint: .bottomTrailing
                                                ),
                                                lineWidth: 1
                                            )
                                    }
                                )
                            }
                            
                            // 30m button
                            Button(action: {
                                skipForward(minutes: 30)
                            }) {
                                VStack(spacing: 4) {
                                    Image(systemName: "forward.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("30m")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(.white)
                                }
                                .frame(width: 64, height: 64)
                                .background(
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .fill(.ultraThinMaterial)
                                        
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .stroke(
                                                LinearGradient(
                                                    gradient: Gradient(colors: [
                                                        Color.white.opacity(0.3),
                                                        Color.white.opacity(0.1)
                                                    ]),
                                                    startPoint: .topLeading,
                                                    endPoint: .bottomTrailing
                                                ),
                                                lineWidth: 1
                                            )
                                    }
                                )
                            }
                        }
                        .padding(.top, 20)
                        .padding(.bottom, screenGeometry.size.height * 0.10)
                    }
                    }
                }
            }
            .opacity(playerOpacity)
        }
        .ignoresSafeArea(.all)
        .statusBar(hidden: !isDismissing)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    // Only respond to primarily vertical drags (more vertical than horizontal)
                    let isVerticalDrag = abs(value.translation.height) > abs(value.translation.width)

                    if value.translation.height > 0 && isVerticalDrag {
                        // Show status bar and plus button immediately when swiping starts
                        if !isDismissing {
                            isDismissing = true
                        }
                        // Smoothly fade out as user drags down
                        let progress = min(1.0, value.translation.height / 200)
                        playerOpacity = 1.0 - progress
                    }
                }
                .onEnded { value in
                    // Only dismiss on primarily vertical drags
                    let isVerticalDrag = abs(value.translation.height) > abs(value.translation.width)

                    if value.translation.height > 100 && isVerticalDrag {
                        // Dismiss - pause player and fade out everything
                        player?.pause()
                        withAnimation(.easeIn(duration: 0.3)) {
                            playerOpacity = 0
                        }
                        stopPlayerImmediately()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            onDismiss()
                        }
                    } else {
                        // Spring back if not enough drag
                        isDismissing = false
                        withAnimation(.easeOut(duration: 0.2)) {
                            playerOpacity = 1.0
                        }
                    }
                }
        )
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            // Start playing immediately
            setupPlayer()

            // Initialize bookmark state
            updateBookmarkState()

            // Fade in everything together
            playerOpacity = 0
            withAnimation(.easeOut(duration: 0.3)) {
                playerOpacity = 1.0
            }

            // Add interruption notification observers
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: .main
            ) { [self] notification in
                handleAudioSessionInterruption(notification: notification)
            }

            // Add route change notification observer for Bluetooth connection changes
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: nil,
                queue: .main
            ) { [self] notification in
                handleAudioSessionRouteChange(notification: notification)
            }
        }
        .onChange(of: currentTime) { _ in
            // Update bookmark state when time changes
            updateBookmarkState()
        }
        .onDisappear {
            // Remove notification observers
            NotificationCenter.default.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: AVAudioSession.routeChangeNotification, object: nil)
            
            stopPlayerImmediately()
            print("VideoPlayerExpandedView disappeared - stopped playback")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            if player != nil {
                wasPlayingBeforeBackground = wasPlayingBeforeBackground || isPlaying
                userPausedFromLockScreen = false

                // Stop thumbnail updates when going to background to save resources
                stopThumbnailUpdateTimer()
                
                // Update now playing info (without generating new thumbnail to avoid strain during lock)
                updateNowPlayingInfo()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            // Just update the now playing info when entering background
            updateNowPlayingInfo()

            // Stop thumbnail timer to prevent background updates
            stopThumbnailUpdateTimer()

            // Save playback state immediately
            PlaybackStateManager.shared.saveImmediately()
            print("💾 Saved video playback state on background")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            updateNowPlayingInfo()
            
            // Restart thumbnail updates when coming to foreground
            if isPlaying {
                startThumbnailUpdateTimer()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            // When app becomes active again (e.g., returning from Twitter)
            // Resume playback if we were playing before
            if wasPlayingBeforeBackground && !userPausedFromLockScreen && !isInterrupted {
                if let player = self.player, player.rate == 0 {
                    player.play()
                    self.isPlaying = true
                }
            }
        }
    }
    
    // Include all the same helper methods from VideoPlayerDetailView
    private func stopPlayerImmediately() {
        print("Stopping player IMMEDIATELY - no delay")
        
        if self.observerAdded, let observer = self.observer, let playerItem = self.playerItem {
            playerItem.removeObserver(observer, forKeyPath: "status")
            self.observer = nil
            self.observerAdded = false
        }
        
        if let player = self.player {
            player.pause()
            player.rate = 0.0
            player.replaceCurrentItem(with: nil)
        }
        
        VideoPlayerManager.shared.stopCurrentPlayer()
        
        if let timeObserver = self.timeObserver {
            self.player?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        
        self.rateObserver?.invalidate()
        self.rateObserver = nil
        
        self.keepAliveTimer?.invalidate()
        self.keepAliveTimer = nil
        self.thumbnailUpdateTimer?.invalidate()
        self.thumbnailUpdateTimer = nil
        
        // No background tasks to end - we don't use them anymore
        
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.stopCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)
        
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil

        self.wasPlayingBeforeBackground = false
        self.userPausedFromLockScreen = false
        self.userIntentionallyPaused = false
        self.isInterrupted = false
    }
    
    private func handleAudioSessionInterruption(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }
        
        switch type {
        case .began:
            // Interruption began (microphone, phone call, etc.)
            print("Audio session interruption began")
            isInterrupted = true
            
            // Record playing state but don't pause - let the system handle transient interruptions
            if isPlaying {
                wasPlayingBeforeBackground = true
            }
            
        case .ended:
            // Interruption ended
            print("Audio session interruption ended")
            isInterrupted = false
            
            // Check if we should resume
            if let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt {
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                
                // Only resume if the interruption option allows it (not for microphone/phone calls)
                if options.contains(.shouldResume) && wasPlayingBeforeBackground && !userPausedFromLockScreen {
                    // Reactivate audio session before resuming
                    do {
                        try AVAudioSession.sharedInstance().setActive(true)
                        player?.play()
                        isPlaying = true
                        updateNowPlayingInfo()
                    } catch {
                        print("Failed to reactivate audio session after interruption: \(error)")
                    }
                }
            }
            
        @unknown default:
            break
        }
    }
    
    private func handleAudioSessionRouteChange(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else {
            return
        }

        print("Audio route changed: \(reason.rawValue)")

        switch reason {
        case .newDeviceAvailable:
            // Bluetooth device or other output connected
            print("New audio device available (e.g., Bluetooth connected)")
            // No need to reconfigure - session is already set up

        case .oldDeviceUnavailable:
            // Bluetooth device or headphones disconnected - pause to avoid blasting on speakers
            print("Old audio device unavailable (e.g., Bluetooth disconnected or headphones unplugged)")
            player?.pause()
            isPlaying = false

        case .categoryChange:
            // Audio session category changed (usually by another app)
            print("Audio category changed")

        default:
            break
        }
    }
    

    
    private func observePlayerRate() {
        guard let player = player else { return }

        rateObserver = player.observe(\.rate, options: [.new]) { player, _ in

            DispatchQueue.main.async {
                let isCurrentlyPlaying = player.rate > 0

                // Update playing state
                if self.isPlaying != isCurrentlyPlaying {
                    print("Player rate changed: \(player.rate), was playing: \(self.isPlaying), now: \(isCurrentlyPlaying)")
                    self.isPlaying = isCurrentlyPlaying
                    self.updateNowPlayingInfo()
                }

                // Only auto-resume if:
                // 1. Rate dropped to 0 unexpectedly
                // 2. We were playing before background
                // 3. User didn't pause from lock screen
                // 4. User didn't intentionally pause
                // 5. Not interrupted
                // 6. Player has valid time (not ended)
                if player.rate == 0 &&
                   self.wasPlayingBeforeBackground &&
                   !self.userPausedFromLockScreen &&
                   !self.userIntentionallyPaused &&
                   !self.isInterrupted &&
                   player.currentTime() < player.currentItem?.duration ?? .zero {
                    print("⚠️ Auto-resuming playback after unexpected pause")

                    // Brief delay to avoid fighting with system
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        // Double check conditions haven't changed
                        if player.rate == 0 &&
                           !self.userPausedFromLockScreen &&
                           !self.userIntentionallyPaused {
                            print("▶️ Executing auto-resume")
                            player.play()
                        }
                    }
                }
            }
        }
    }
    
    private func startKeepAliveTimer() {
        // Keep-alive timer removed - not needed with proper background audio setup
    }
    
    private func stopKeepAliveTimer() {
        // Keep-alive timer removed - not needed with proper background audio setup
    }
    
    private func setupRemoteCommandCenter() {
        let commandCenter = MPRemoteCommandCenter.shared()
        
        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.stopCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)
        
        commandCenter.playCommand.isEnabled = true
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.stopCommand.isEnabled = true
        
        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: 900)]
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: 900)]
        
        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.isEnabled = true
        
        commandCenter.playCommand.addTarget { _ in

            DispatchQueue.main.async {
                print("▶️ Lock screen play command received")
                self.userPausedFromLockScreen = false
                self.userIntentionallyPaused = false // Lock screen play clears intentional pause
                self.wasPlayingBeforeBackground = true
                self.isInterrupted = false

                // Ensure audio session is active
                do {
                    try AVAudioSession.sharedInstance().setActive(true, options: [])
                } catch {
                    print("Failed to activate audio session for play: \(error)")
                }

                self.player?.play()
                self.isPlaying = true
                self.updateNowPlayingInfo()
            }
            return .success
        }

        commandCenter.pauseCommand.addTarget { _ in

            DispatchQueue.main.async {
                print("⏸️ Lock screen pause command received")
                // User manually paused from lock screen/Bluetooth
                self.userPausedFromLockScreen = true
                self.userIntentionallyPaused = true // Lock screen pause is intentional
                self.wasPlayingBeforeBackground = false
                self.player?.pause()
                self.isPlaying = false
                self.updateNowPlayingInfo()
            }
            return .success
        }

        commandCenter.stopCommand.addTarget { _ in

            DispatchQueue.main.async {
                print("⏹️ Lock screen stop command received")
                self.userPausedFromLockScreen = true
                self.userIntentionallyPaused = true // Lock screen stop is intentional
                self.wasPlayingBeforeBackground = false
                self.player?.pause()
                self.isPlaying = false
                self.updateNowPlayingInfo()
            }
            return .success
        }
        
        commandCenter.skipForwardCommand.addTarget { event in
            guard let player = self.player else { return .commandFailed }
            self.skipForward(minutes: 15)
            return .success
        }
        
        commandCenter.skipBackwardCommand.addTarget { event in
            guard let player = self.player else { return .commandFailed }
            self.skipBackward(minutes: 15)
            return .success
        }
        
        commandCenter.nextTrackCommand.addTarget { _ in
            guard let player = self.player else { return .commandFailed }
            self.skipForward(minutes: 15)
            return .success
        }
        
        commandCenter.previousTrackCommand.addTarget { _ in
            guard let player = self.player else { return .commandFailed }
            self.skipBackward(minutes: 15)
            return .success
        }
    }
    
    private func updateNowPlayingInfo() {
        guard let player = player, let playerItem = playerItem else { return }
        guard playerItem.status == .readyToPlay else { return }

        var nowPlayingInfo = [String: Any]()
        nowPlayingInfo[MPMediaItemPropertyTitle] = "Cue"

        let duration = playerItem.duration
        if duration.isValid && !duration.isIndefinite {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration.seconds
        }

        let currentTime = player.currentTime()
        if currentTime.isValid {
            nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime.seconds
        }

        // Use isPlaying state instead of player.rate to handle seeking properly
        // During seeks, player.rate can be 0 even if video should be playing
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        
        let thumbnailToUse = currentThumbnail ?? video.thumbnail
        if let thumbnail = thumbnailToUse {
            let highResSize = CGSize(width: 1000, height: 1000)
            let artwork = MPMediaItemArtwork(boundsSize: highResSize) { size in
                return thumbnail
            }
            nowPlayingInfo[MPMediaItemPropertyArtwork] = artwork
        }
        
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }
    
    private func generateThumbnailFromCurrentTime() {
        guard let player = player,
              let playerItem = playerItem else {
            return
        }
        
        let currentTime = player.currentTime()
        guard currentTime.isValid else { return }
        
        let asset = playerItem.asset
        
        let imageGenerator = AVAssetImageGenerator(asset: asset)
        imageGenerator.appliesPreferredTrackTransform = true
        imageGenerator.requestedTimeToleranceAfter = .zero
        imageGenerator.requestedTimeToleranceBefore = .zero
        imageGenerator.maximumSize = CGSize(width: 1000, height: 1000)
        
        Task {
            do {
                let cgImage = try await imageGenerator.image(at: currentTime).image
                let thumbnail = UIImage(cgImage: cgImage)
                
                await MainActor.run {
                    self.currentThumbnail = thumbnail
                    self.updateNowPlayingInfo()
                }
            } catch {
                print("Failed to generate thumbnail: \(error)")
            }
        }
    }
    
    private func startThumbnailUpdateTimer() {
        thumbnailUpdateTimer?.invalidate()
        generateThumbnailFromCurrentTime()
        
        thumbnailUpdateTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
            self.generateThumbnailFromCurrentTime()
        }
        
        if let timer = thumbnailUpdateTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    
    private func stopThumbnailUpdateTimer() {
        thumbnailUpdateTimer?.invalidate()
        thumbnailUpdateTimer = nil
    }
    
    private func setupPlayer() {
        if video.url.scheme == "placeholder", let assetIdentifier = video.assetIdentifier {
            isLoadingVideo = true
            loadingError = nil

            Task {
                if let actualURL = await loadVideoURL(for: assetIdentifier) {
                    await MainActor.run {
                        let playerItem = AVPlayerItem(url: actualURL)
                        self.playerItem = playerItem
                        self.player = AVPlayer(playerItem: playerItem)

                        VideoPlayerManager.shared.setCurrentPlayer(self.player)

                        self.player?.automaticallyWaitsToMinimizeStalling = false
                        self.player?.allowsExternalPlayback = true

                        // CRITICAL: Ensure audio is NOT muted
                        self.player?.isMuted = false
                        self.player?.volume = 1.0
                        print("🔊 Player audio configured: isMuted=\(self.player?.isMuted ?? true), volume=\(self.player?.volume ?? 0)")

                        self.player?.preventsDisplaySleepDuringVideoPlayback = true

                        // Enable background playback
                        if #available(iOS 16.0, *) {
                            self.player?.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
                        }

                        // Double-check audio session is active
                        do {
                            let audioSession = AVAudioSession.sharedInstance()
                            if !audioSession.isOtherAudioPlaying {
                                try audioSession.setActive(true, options: [])
                            }
                            print("🔊 Audio session active: category=\(audioSession.category.rawValue), volume=\(audioSession.outputVolume)")
                        } catch {
                            print("❌ Failed to activate audio session: \(error)")
                        }

                        self.setupRemoteCommandCenter()

                        // Preload thumbnails for timeline if video is 15 minutes or longer
                        if self.duration >= 900 {
                            Task {
                                await VideoThumbnailCache.shared.preloadThumbnails(
                                    for: assetIdentifier,
                                    duration: self.duration
                                )
                            }
                        }

                        NotificationCenter.default.addObserver(
                            forName: .AVPlayerItemNewErrorLogEntry,
                            object: playerItem,
                            queue: .main
                        ) { _ in
                            self.updateNowPlayingInfo()
                        }

                        NotificationCenter.default.addObserver(
                            forName: .AVPlayerItemDidPlayToEndTime,
                            object: playerItem,
                            queue: .main
                        ) { _ in
                            print("Video ended, dismissing and selecting next video")
                            // Get current video before dismissing
                            let currentVideo = self.video

                            // Pause the player and clean up
                            self.player?.pause()
                            self.stopPlayerImmediately()

                            // Dismiss current player, then select and start next video
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                self.onDismiss()
                                // After dismissal, select and start next video
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                                    // Set next video which will trigger the player to appear and start
                                    self.onVideoEnd(currentVideo)
                                }
                            }
                        }

                        let playerObserver = PlayerObserver()
                        playerObserver.onStatusChange = {
                            self.updateNowPlayingInfo()
                        }
                        self.observer = playerObserver
                        playerItem.addObserver(playerObserver, forKeyPath: "status", options: [.new], context: nil)
                        self.observerAdded = true

                        self.updateNowPlayingInfo()
                        self.observePlayerRate()
                        self.setupTimeObserver()
                        self.startThumbnailUpdateTimer()

                        let durationSeconds = playerItem.duration.seconds
                        if durationSeconds.isFinite {
                            self.duration = durationSeconds
                        }

                        // Mark loading complete
                        self.isLoadingVideo = false

                        // Check if we should restore to a specific position
                        if let state = PlaybackStateManager.shared.getLastPlaybackState(),
                           state.source == .video,
                           state.identifier == assetIdentifier {
                            print("🎯 Seeking to restored position: \(state.position)s")
                            let seekTime = CMTime(seconds: state.position, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
                            self.player?.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero)
                            self.currentTime = state.position

                            // Hide bookmark controls on auto-restore
                            self.hideBookmarkControlsOnRestore = true

                            // Show bookmark controls again after 5 seconds
                            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                                self.hideBookmarkControlsOnRestore = false
                            }

                            // Auto-play from restored position
                            do {
                                try AVAudioSession.sharedInstance().setActive(true)
                            } catch {
                                print("Failed to activate audio session: \(error)")
                            }
                            // Ensure audio is unmuted before playing
                            self.player?.isMuted = false
                            self.player?.volume = 1.0
                            print("🔊 Starting playback - isMuted=\(self.player?.isMuted ?? true), volume=\(self.player?.volume ?? 0)")

                            self.player?.play()
                            self.isPlaying = true
                            self.wasPlayingBeforeBackground = true
                        } else {
                            // Auto-play if we should (either first video or next video after previous ended)
                            // Always play on first load, or if shouldAutoPlayNextVideo is set (from previous video ending)
                            let shouldAutoPlay = VideoPlayerExpandedView.shouldAutoPlayNextVideo || !self.wasPlayingBeforeBackground
                            if shouldAutoPlay {
                                // Ensure audio session is active before starting playback
                                do {
                                    try AVAudioSession.sharedInstance().setActive(true)
                                } catch {
                                    print("Failed to activate audio session before auto-play: \(error)")
                                }
                                self.player?.play()
                                self.isPlaying = true
                                self.wasPlayingBeforeBackground = true
                                // Reset static flag after using it
                                VideoPlayerExpandedView.shouldAutoPlayNextVideo = false
                            }
                        }
                    }
                } else {
                    await MainActor.run {
                        print("Failed to load video URL for: \(assetIdentifier)")
                        self.isLoadingVideo = false
                        self.loadingError = "Failed to load video. The video may be in iCloud or unavailable."
                    }
                }
            }
        } else {
            let url = video.url
            let playerItem = AVPlayerItem(url: url)
            self.playerItem = playerItem
            player = AVPlayer(playerItem: playerItem)
            
            VideoPlayerManager.shared.setCurrentPlayer(player)
            
            player?.automaticallyWaitsToMinimizeStalling = false
            player?.allowsExternalPlayback = true

            // CRITICAL: Ensure audio is NOT muted
            player?.isMuted = false
            player?.volume = 1.0
            print("🔊 Player audio configured: isMuted=\(player?.isMuted ?? true), volume=\(player?.volume ?? 0)")

            player?.preventsDisplaySleepDuringVideoPlayback = true

            // Double-check audio session is active
            do {
                let audioSession = AVAudioSession.sharedInstance()
                if !audioSession.isOtherAudioPlaying {
                    try audioSession.setActive(true, options: [])
                }
                print("🔊 Audio session active: category=\(audioSession.category.rawValue), volume=\(audioSession.outputVolume)")
            } catch {
                print("❌ Failed to activate audio session: \(error)")
            }

            setupRemoteCommandCenter()
            
            // Preload thumbnails for timeline if video is 15 minutes or longer
            if self.duration >= 900 {
                Task {
                    await VideoThumbnailCache.shared.preloadThumbnails(
                        for: video.assetIdentifier ?? video.id,
                        duration: self.duration
                    )
                }
            }
            
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemNewErrorLogEntry,
                object: playerItem,
                queue: .main
            ) { _ in
                self.updateNowPlayingInfo()
            }
            
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: playerItem,
                queue: .main
            ) { _ in
                print("Video ended, dismissing and selecting next video")
                // Get current video before dismissing
                let currentVideo = self.video
                
                // Pause the player and clean up
                self.player?.pause()
                self.stopPlayerImmediately()
                
                // Dismiss current player, then select and start next video
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.onDismiss()
                    // After dismissal, select and start next video
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        // Set next video which will trigger the player to appear and start
                        self.onVideoEnd(currentVideo)
                    }
                }
            }
            
            let playerObserver = PlayerObserver()
            playerObserver.onStatusChange = {
                self.updateNowPlayingInfo()
            }
            self.observer = playerObserver
            playerItem.addObserver(playerObserver, forKeyPath: "status", options: [.new], context: nil)
            self.observerAdded = true
            
            updateNowPlayingInfo()
            observePlayerRate()
            setupTimeObserver()
            startThumbnailUpdateTimer()
            
            let durationSeconds = playerItem.duration.seconds
            if durationSeconds.isFinite {
                self.duration = durationSeconds
            }
            
            // Auto-play if we should (either first video or next video after previous ended)
            // Always play on first load, or if shouldAutoPlayNextVideo is set (from previous video ending)
            let shouldAutoPlay = VideoPlayerExpandedView.shouldAutoPlayNextVideo || !wasPlayingBeforeBackground
            if shouldAutoPlay {
                // Ensure audio session is active before starting playback
                do {
                    try AVAudioSession.sharedInstance().setActive(true)
                } catch {
                    print("Failed to activate audio session before auto-play: \(error)")
                }
                // Ensure audio is unmuted before playing
                player?.isMuted = false
                player?.volume = 1.0
                print("🔊 Starting playback - isMuted=\(player?.isMuted ?? true), volume=\(player?.volume ?? 0)")

                player?.play()
                isPlaying = true
                wasPlayingBeforeBackground = true
                // Reset static flag after using it
                VideoPlayerExpandedView.shouldAutoPlayNextVideo = false
            }
        }
    }
    
    private func setupTimeObserver() {
        guard let player = player else { return }
        
        let interval = CMTime(seconds: 0.1, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            guard !self.isDragging && !self.isSeeking else { return }
            self.currentTime = time.seconds

            // Save playback state for restoration after app termination
            if let assetIdentifier = self.video.assetIdentifier {
                PlaybackStateManager.shared.saveVideoPlayback(
                    assetIdentifier: assetIdentifier,
                    position: time.seconds
                )
            }

            if let playerItem = self.playerItem, playerItem.duration.isValid && !playerItem.duration.isIndefinite {
                self.duration = playerItem.duration.seconds
            }

            self.isPlaying = player.rate > 0
        }
    }
    
    private func togglePlayPause() {
        guard let player = player else { return }

        print("🎮 Toggle play/pause: current state isPlaying=\(isPlaying)")

        if isPlaying {
            print("⏸️ User pausing playback")
            player.pause()
            isPlaying = false
            wasPlayingBeforeBackground = false
            userIntentionallyPaused = true // User explicitly paused
        } else {
            print("▶️ User resuming playback")
            // Ensure audio is unmuted before playing
            player.isMuted = false
            player.volume = 1.0
            player.play()
            isPlaying = true
            wasPlayingBeforeBackground = true
            userIntentionallyPaused = false // User explicitly played
        }
        updateNowPlayingInfo()
    }
    
    private func seekToTime(_ time: Double) {
        guard let player = player else { return }

        let seekTime = CMTime(seconds: time, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
            if completed {
                // Don't update currentTime here - it's already set optimistically
                // Wait a moment for the player to fully update before allowing time observer to resume
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.isDragging = false
                    self.isSeeking = false
                }
                self.updateNowPlayingInfo()
            }
        }
    }
    
    private func skipBackward(minutes: Int) {
        guard let player = player else { return }
        
        let currentTime = player.currentTime()
        let skipInterval = CMTime(seconds: Double(minutes * 60), preferredTimescale: currentTime.timescale)
        var newTime = CMTimeSubtract(currentTime, skipInterval)
        
        if CMTimeCompare(newTime, CMTime.zero) < 0 {
            newTime = CMTime.zero
        }
        
        if let playerItem = playerItem {
            let duration = playerItem.duration
            if duration.isValid && !duration.isIndefinite {
                let newTimeSeconds = max(newTime.seconds, 0)
                let snappedSeconds = round(newTimeSeconds / 900) * 900
                let finalTime = max(snappedSeconds, 0)
                
                let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
                let seekTimeSeconds = seekTime.seconds
                
                isSeeking = true
                withAnimation(.easeOut(duration: 0.3)) {
                    self.currentTime = seekTimeSeconds
                }

                player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                    if completed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            self.isSeeking = false
                        }
                        self.updateNowPlayingInfo()
                    }
                }
            } else {
                let newTimeSeconds = max(newTime.seconds, 0)
                let snappedSeconds = round(newTimeSeconds / 900) * 900
                let finalTime = max(snappedSeconds, 0)

                let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
                let seekTimeSeconds = seekTime.seconds

                isSeeking = true
                withAnimation(.easeOut(duration: 0.3)) {
                    self.currentTime = seekTimeSeconds
                }

                player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                    if completed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            self.isSeeking = false
                        }
                        self.updateNowPlayingInfo()
                    }
                }
            }
        } else {
            let newTimeSeconds = max(newTime.seconds, 0)
            let snappedSeconds = round(newTimeSeconds / 900) * 900
            let finalTime = max(snappedSeconds, 0)
            
            let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
            let seekTimeSeconds = seekTime.seconds
            
            isSeeking = true
            withAnimation(.easeOut(duration: 0.3)) {
                self.currentTime = seekTimeSeconds
            }

            player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                if completed {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        self.isSeeking = false
                    }
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    private func skipForward(minutes: Int) {
        guard let player = player else { return }
        
        let currentTime = player.currentTime()
        let currentTimeSeconds = currentTime.seconds
        let skipInterval = CMTime(seconds: Double(minutes * 60), preferredTimescale: currentTime.timescale)
        var newTime = CMTimeAdd(currentTime, skipInterval)
        
        if let playerItem = playerItem {
            let duration = playerItem.duration
            if duration.isValid && !duration.isIndefinite {
                let durationSeconds = duration.seconds
                
                let targetTimeSeconds: Double
                if minutes == 15 || minutes == 30 {
                    let newTimeSeconds = newTime.seconds
                    let snappedSeconds = round(newTimeSeconds / 900) * 900
                    targetTimeSeconds = min(snappedSeconds, durationSeconds)
                } else {
                    targetTimeSeconds = min(newTime.seconds, durationSeconds)
                }
                
                let timeRemaining = durationSeconds - currentTimeSeconds
                let skipAmount = Double(minutes * 60)
                
                if timeRemaining <= skipAmount || targetTimeSeconds >= durationSeconds {
                    print("Skip would go past video end, dismissing and selecting next video")
                    let currentVideo = self.video
                    self.player?.pause()
                    self.stopPlayerImmediately()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        self.onDismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            self.onVideoEnd(currentVideo)
                        }
                    }
                    return
                }
                
                let seekTime = CMTime(seconds: targetTimeSeconds, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
                let seekTimeSeconds = seekTime.seconds
                
                isSeeking = true
                withAnimation(.easeOut(duration: 0.3)) {
                    self.currentTime = seekTimeSeconds
                }
                
                player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                    if completed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            self.isSeeking = false
                        }
                        self.updateNowPlayingInfo()
                    }
                }
            } else {
                let finalTime: Double
                if minutes == 15 || minutes == 30 {
                    let snappedSeconds = round(newTime.seconds / 900) * 900
                    finalTime = snappedSeconds
                } else {
                    finalTime = newTime.seconds
                }
                
                let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
                let seekTimeSeconds = seekTime.seconds
                
                isSeeking = true
                withAnimation(.easeOut(duration: 0.3)) {
                    self.currentTime = seekTimeSeconds
                }
                
                player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                    if completed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            self.isSeeking = false
                        }
                        self.updateNowPlayingInfo()
                    }
                }
            }
        } else {
            let finalTime: Double
            if minutes == 15 || minutes == 30 {
                let snappedSeconds = round(newTime.seconds / 900) * 900
                finalTime = snappedSeconds
            } else {
                finalTime = newTime.seconds
            }
            
            let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
            let seekTimeSeconds = seekTime.seconds
            
            isSeeking = true
            withAnimation(.easeOut(duration: 0.3)) {
                self.currentTime = seekTimeSeconds
            }
            
            player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                if completed {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        self.isSeeking = false
                    }
                    self.updateNowPlayingInfo()
                }
            }
        }
    }
    
    private func loadVideoURL(for identifier: String) async -> URL? {
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = fetchResult.firstObject else {
            print("Asset not found for identifier: \(identifier)")
            return nil
        }

        var videoURL: URL?
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic

        // Add timeout to prevent indefinite hanging
        let result = await withTaskGroup(of: URL?.self, returning: URL?.self) { group in
            group.addTask {
                await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
                    PHImageManager.default().requestAVAsset(
                        forVideo: asset,
                        options: options
                    ) { avAsset, _, info in
                        if let info = info {
                            if let error = info[PHImageErrorKey] as? Error {
                                print("Error loading video: \(error.localizedDescription)")
                            }
                            if let cancelled = info[PHImageCancelledKey] as? Bool, cancelled {
                                print("Video loading was cancelled")
                            }
                        }

                        if let urlAsset = avAsset as? AVURLAsset {
                            print("Successfully loaded video URL: \(urlAsset.url)")
                            continuation.resume(returning: urlAsset.url)
                        } else {
                            print("Failed to get URL from AVAsset")
                            continuation.resume(returning: nil)
                        }
                    }
                }
            }

            // Timeout task
            group.addTask {
                try? await Task.sleep(nanoseconds: 10_000_000_000) // 10 seconds
                print("Video URL loading timed out for identifier: \(identifier)")
                return nil
            }

            // Return first result (either URL or timeout)
            guard let firstResult = await group.next() else {
                return nil
            }

            group.cancelAll()
            return firstResult
        }

        return result
    }

    // MARK: - Bookmark Functions

    private func updateBookmarkState() {
        isBookmarked = bookmarkManager.hasBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime)
    }

    private func toggleBookmark() {
        if isBookmarked {
            bookmarkManager.removeBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime)
            updateBookmarkState()
        } else {
            // Pre-generate thumbnail from current video frame immediately
            let bookmarkTimestamp = currentTime

            // CRITICAL: Generate thumbnail synchronously using priority task
            Task { @MainActor in
                let cache = VideoThumbnailCache.shared

                // Generate thumbnail from the player (this is reasonably fast)
                let thumbnail: UIImage?
                if let player = player, let playerItem = playerItem {
                    thumbnail = await generateThumbnailFromPlayer(player: player, at: bookmarkTimestamp)
                } else {
                    // Fall back to cache-based generation
                    thumbnail = await cache.thumbnail(for: assetIdentifier, at: bookmarkTimestamp)
                }

                // Store in cache if we got a thumbnail
                if let thumbnail = thumbnail {
                    await cache.storeThumbnail(thumbnail, for: assetIdentifier, at: bookmarkTimestamp)

                    // CRITICAL: Ensure the cache write completes by doing a read-back
                    // This guarantees the thumbnail is available when BookmarkScrubberView loads
                    let _ = await cache.getCachedThumbnail(for: assetIdentifier, at: bookmarkTimestamp)

                    // NOW add the bookmark - the thumbnail is definitely cached and readable
                    bookmarkManager.addBookmark(videoIdentifier: assetIdentifier, timestamp: bookmarkTimestamp)
                    updateBookmarkState()
                } else {
                    print("⚠️ Failed to generate thumbnail for bookmark")
                }
            }
        }
    }

    private func generateThumbnailFromPlayer(player: AVPlayer, at timestamp: TimeInterval) async -> UIImage? {
        guard let playerItem = player.currentItem else { return nil }

        let asset = playerItem.asset
        let imageGenerator = AVAssetImageGenerator(asset: asset)
        imageGenerator.appliesPreferredTrackTransform = true
        imageGenerator.requestedTimeToleranceAfter = .zero
        imageGenerator.requestedTimeToleranceBefore = .zero
        imageGenerator.maximumSize = CGSize(width: 160, height: 120)

        let time = CMTime(seconds: timestamp, preferredTimescale: 600)

        do {
            let cgImage = try await imageGenerator.image(at: time).image
            return UIImage(cgImage: cgImage)
        } catch {
            print("Failed to generate thumbnail from player: \(error)")
            return nil
        }
    }

    private func navigateToPreviousBookmark() {
        guard let bookmark = bookmarkManager.previousBookmark(videoIdentifier: assetIdentifier, beforeTimestamp: currentTime) else {
            return
        }
        isSeeking = true
        currentTime = bookmark.timestamp
        seekToTime(bookmark.timestamp)
    }

    private func navigateToNextBookmark() {
        guard let bookmark = bookmarkManager.nextBookmark(videoIdentifier: assetIdentifier, afterTimestamp: currentTime) else {
            return
        }
        isSeeking = true
        currentTime = bookmark.timestamp
        seekToTime(bookmark.timestamp)
    }
}

struct VideoPlayerDetailView: View {
    let video: VideoItem
    let allVideos: [VideoItem]
    let onVideoEnd: () -> Void
    @Environment(\.dismiss) var dismiss
    @State private var player: AVPlayer?
    @State private var playerItem: AVPlayerItem?
    @State private var timeObserver: Any?
    @State private var observer: PlayerObserver?
    @State private var observerAdded = false
    @State private var rateObserver: NSKeyValueObservation?
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isDragging = false
    @State private var isSeeking = false
    @State private var wasPlayingBeforeBackground = false
    @State private var userPausedFromLockScreen = false
    @State private var userIntentionallyPaused = false // Track explicit user pause to prevent auto-resume conflicts
    @State private var isInterrupted = false
    @State private var keepAliveTimer: Timer?
    @State private var thumbnailUpdateTimer: Timer?
    @State private var currentThumbnail: UIImage?

    // Bookmark state
    @StateObject private var bookmarkManager = BookmarkManager.shared
    @State private var isBookmarked = false
    
    // Computed property for asset identifier used by bookmark controls
    private var assetIdentifier: String {
        video.assetIdentifier ?? video.id
    }
    
    class PlayerObserver: NSObject {
        var onStatusChange: (() -> Void)?
        
        override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey : Any]?, context: UnsafeMutableRawPointer?) {
            if keyPath == "status" {
                onStatusChange?()
            }
        }
    }
    
    var body: some View {
        GeometryReader { screenGeometry in
            ZStack {
                // Blurred background video
                if let player = player {
                    BlurredBackgroundVideoView(player: player)
                        .ignoresSafeArea()
                }
                
                VStack(spacing: 0) {
                    ZStack {
                        if let player = player {
                            CustomVideoPlayerView(player: player)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .ignoresSafeArea()
                        } else {
                            ProgressView()
                                .tint(.white)
                        }
                    }
                    
                    Spacer()

                    // Controls section at the bottom
                    VStack(spacing: 0) {
                        // Note: CustomScrubberView was removed. This view is not currently used.

                        // Controls: Play/Pause and Skip buttons
                        VideoPlayerControls(
                            isPlaying: isPlaying,
                            onPlayPause: { togglePlayPause() },
                            onSkipForward: { minutes in skipForward(minutes: minutes) }
                        )
                        .padding(.top, 20)
                        .padding(.bottom, screenGeometry.size.height * 0.10)
                    }
                }
            }
        }
        .ignoresSafeArea(.all)
        .statusBar(hidden: true)
        .gesture(
            DragGesture(minimumDistance: 50)
                .onEnded { value in
                    if value.translation.height > 100 {
                        // Stop everything IMMEDIATELY - no delay
                        stopPlayerImmediately()
                        dismiss()
                    }
                }
        )
            .onAppear {
                setupPlayer()
                
                // Initialize bookmark state
                updateBookmarkState()
            }
            .onChange(of: currentTime) { _ in
                // Update bookmark state when time changes
                updateBookmarkState()
            }
            .onDisappear {
                // Stop player immediately when view disappears (backup in case Done wasn't called)
                stopPlayerImmediately()
                print("VideoPlayerDetailView disappeared - stopped playback")
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                // Track if player was playing before going to background
                if player != nil {
                    wasPlayingBeforeBackground = wasPlayingBeforeBackground || isPlaying
                    userPausedFromLockScreen = false

                    // Stop thumbnail updates when going to background to save resources
                    stopThumbnailUpdateTimer()
                    
                    // Update now playing info (without generating new thumbnail to avoid strain during lock)
                    updateNowPlayingInfo()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                // Just update the now playing info when entering background
                updateNowPlayingInfo()
                
                // Stop thumbnail timer to prevent background updates
                stopThumbnailUpdateTimer()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                // Update when app comes to foreground
                updateNowPlayingInfo()
                
                // Restart thumbnail updates when coming to foreground
                if isPlaying {
                    startThumbnailUpdateTimer()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                // When app becomes active again (e.g., returning from Twitter)
                // Resume playback if we were playing before
                if wasPlayingBeforeBackground && !userPausedFromLockScreen && !isInterrupted {
                    if let player = self.player, player.rate == 0 {
                        player.play()
                        self.isPlaying = true
                    }
                }
            }
        }
    
    private func stopPlayerImmediately() {
        print("Stopping player IMMEDIATELY - no delay")
        
        // Clean up player item observer FIRST (before replacing item)
        if self.observerAdded, let observer = self.observer, let playerItem = self.playerItem {
            // Only remove if we actually added it
            playerItem.removeObserver(observer, forKeyPath: "status")
            self.observer = nil
            self.observerAdded = false
        }
        
        // Stop player IMMEDIATELY - synchronous, no async operations
        if let player = self.player {
            player.pause()
            player.rate = 0.0
            player.replaceCurrentItem(with: nil)
        }
        
        // Remove from shared manager IMMEDIATELY
        VideoPlayerManager.shared.stopCurrentPlayer()
        
        // Clean up time observer IMMEDIATELY
        if let timeObserver = self.timeObserver {
            self.player?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        
        // Clean up rate observer IMMEDIATELY
        self.rateObserver?.invalidate()
        self.rateObserver = nil
        
        // Stop timers IMMEDIATELY
        self.keepAliveTimer?.invalidate()
        self.keepAliveTimer = nil
        self.thumbnailUpdateTimer?.invalidate()
        self.thumbnailUpdateTimer = nil
        
        // No background tasks to end - we don't use them anymore
        
        // Clean up remote command center IMMEDIATELY
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.stopCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        
        // Clear now playing info IMMEDIATELY
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        
        // Reset state
        self.wasPlayingBeforeBackground = false
        self.userPausedFromLockScreen = false
    }
    

    
    private func observePlayerRate() {
        guard let player = player else { return }
        
        // Observe player rate to update playing state
        rateObserver = player.observe(\.rate, options: [.new, .initial]) { player, _ in
            DispatchQueue.main.async {
                self.isPlaying = player.rate > 0
                self.updateNowPlayingInfo()
                
                // Auto-resume if needed (without calling setActive)
                if player.rate == 0 && self.wasPlayingBeforeBackground && !self.userPausedFromLockScreen && !self.isInterrupted {
                    player.play()
                }
            }
        }
    }
    
    private func startKeepAliveTimer() {
        // Stop any existing timer
        keepAliveTimer?.invalidate()
        
        // Create a timer that runs every 0.05 seconds to ensure player keeps playing
        // This aggressive timer prevents ANY pause from happening
        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            guard let player = self.player else {
                return
            }
            
            // Only intervene if we were playing before background AND user didn't pause
            guard self.wasPlayingBeforeBackground && !self.userPausedFromLockScreen else {
                return
            }
            
            // If player rate dropped to 0, immediately resume
            if player.rate == 0 {
                player.play()
            }
        }
        
        // Add timer to main run loop to ensure it runs even during transitions
        RunLoop.main.add(keepAliveTimer!, forMode: .common)
    }
    
    private func stopKeepAliveTimer() {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
    }
    
    private func setupRemoteCommandCenter() {
        // Enable remote command center for lock screen controls
        let commandCenter = MPRemoteCommandCenter.shared()
        
        // Clear any existing targets first
        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.stopCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)
        
        // Enable basic playback commands
        commandCenter.playCommand.isEnabled = true
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.stopCommand.isEnabled = true
        
        // Enable skip commands (fast forward/rewind)
        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: 900)] // 15 minutes = 900 seconds
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: 900)] // 15 minutes = 900 seconds
        
        // Also enable next/previous track as fast forward/rewind
        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.isEnabled = true
        
        commandCenter.playCommand.addTarget { _ in

            DispatchQueue.main.async {
                print("Lock screen play command received (DetailView)")
                self.userPausedFromLockScreen = false
                self.wasPlayingBeforeBackground = true
                self.isInterrupted = false

                // Ensure audio session is active
                do {
                    try AVAudioSession.sharedInstance().setActive(true, options: [])
                } catch {
                    print("Failed to activate audio session for play: \(error)")
                }

                self.player?.play()
                self.isPlaying = true
                self.updateNowPlayingInfo()
            }
            return .success
        }

        commandCenter.pauseCommand.addTarget { _ in

            DispatchQueue.main.async {
                print("Lock screen pause command received (DetailView)")
                // User manually paused from lock screen
                self.userPausedFromLockScreen = true
                self.wasPlayingBeforeBackground = false
                self.player?.pause()
                self.isPlaying = false
                self.updateNowPlayingInfo()
            }
            return .success
        }

        commandCenter.stopCommand.addTarget { _ in

            DispatchQueue.main.async {
                print("Lock screen stop command received (DetailView)")
                self.userPausedFromLockScreen = true
                self.wasPlayingBeforeBackground = false
                self.player?.pause()
                self.isPlaying = false
                self.updateNowPlayingInfo()
            }
            return .success
        }
        
        // Fast forward (skip forward 15 minutes)
        commandCenter.skipForwardCommand.addTarget { event in
            guard let player = self.player else { return .commandFailed }
            self.skipForward(minutes: 15)
            return .success
        }
        
        // Rewind (skip backward 15 minutes)
        commandCenter.skipBackwardCommand.addTarget { event in
            guard let player = self.player else { return .commandFailed }
            self.skipBackward(minutes: 15)
            return .success
        }
        
        // Next track as fast forward
        commandCenter.nextTrackCommand.addTarget { _ in
            guard let player = self.player else { return .commandFailed }
            self.skipForward(minutes: 15)
            return .success
        }
        
        // Previous track as rewind
        commandCenter.previousTrackCommand.addTarget { _ in
            guard let player = self.player else { return .commandFailed }
            self.skipBackward(minutes: 15)
            return .success
        }
    }
    
    private func updateNowPlayingInfo() {
        guard let player = player, let playerItem = playerItem else { return }
        
        // Only update if player item is ready
        guard playerItem.status == .readyToPlay else { return }
        
        var nowPlayingInfo = [String: Any]()
        
        // Set app name as title
        nowPlayingInfo[MPMediaItemPropertyTitle] = "Cue"
        
        let duration = playerItem.duration
        if duration.isValid && !duration.isIndefinite {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration.seconds
        }
        
        let currentTime = player.currentTime()
        if currentTime.isValid {
            nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime.seconds
        }

        // Use isPlaying state instead of player.rate to handle seeking properly
        // During seeks, player.rate can be 0 even if video should be playing
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0

        // Use current thumbnail if available, otherwise fall back to video thumbnail
        let thumbnailToUse = currentThumbnail ?? video.thumbnail
        if let thumbnail = thumbnailToUse {
            // Use high resolution for lock screen (1000x1000 for better quality)
            let highResSize = CGSize(width: 1000, height: 1000)
            let artwork = MPMediaItemArtwork(boundsSize: highResSize) { size in
                // Return the thumbnail scaled to the requested size
                return thumbnail
            }
            nowPlayingInfo[MPMediaItemPropertyArtwork] = artwork
        }
        
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }
    
    private func generateThumbnailFromCurrentTime() {
        guard let player = player,
              let playerItem = playerItem else {
            return
        }
        
        let currentTime = player.currentTime()
        guard currentTime.isValid else { return }
        
        let asset = playerItem.asset
        
        // Generate thumbnail at current video position with high resolution
        let imageGenerator = AVAssetImageGenerator(asset: asset)
        imageGenerator.appliesPreferredTrackTransform = true
        imageGenerator.requestedTimeToleranceAfter = .zero
        imageGenerator.requestedTimeToleranceBefore = .zero
        
        // Use high resolution (1000x1000) for better quality on lock screen
        imageGenerator.maximumSize = CGSize(width: 1000, height: 1000)
        
        Task {
            do {
                let cgImage = try await imageGenerator.image(at: currentTime).image
                let thumbnail = UIImage(cgImage: cgImage)
                
                await MainActor.run {
                    self.currentThumbnail = thumbnail
                    self.updateNowPlayingInfo()
                }
            } catch {
                print("Failed to generate thumbnail: \(error)")
            }
        }
    }
    
    private func startThumbnailUpdateTimer() {
        // Stop any existing timer
        thumbnailUpdateTimer?.invalidate()
        
        // Generate initial thumbnail
        generateThumbnailFromCurrentTime()
        
        // Create a timer that updates the thumbnail every 30 seconds
        thumbnailUpdateTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { _ in
            self.generateThumbnailFromCurrentTime()
        }
        
        // Add timer to main run loop to ensure it runs even during transitions
        if let timer = thumbnailUpdateTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    
    private func stopThumbnailUpdateTimer() {
        thumbnailUpdateTimer?.invalidate()
        thumbnailUpdateTimer = nil
    }
    
    private func setupPlayer() {
        // Check if we need to load the actual video URL (lazy loading)
        if video.url.scheme == "placeholder", let assetIdentifier = video.assetIdentifier {
            // Load the actual video URL
            Task {
                if let actualURL = await loadVideoURL(for: assetIdentifier) {
                    await MainActor.run {
                        let playerItem = AVPlayerItem(url: actualURL)
                        self.playerItem = playerItem
                        self.player = AVPlayer(playerItem: playerItem)
                        
                        // Register with shared manager to ensure only one video plays at a time
                        VideoPlayerManager.shared.setCurrentPlayer(self.player)
                        
                        // Configure player for background playback
                        self.player?.automaticallyWaitsToMinimizeStalling = false
                        self.player?.allowsExternalPlayback = true // Allow AirPlay
                        
                        // Ensure audio plays even when silent switch is on
                        self.player?.isMuted = false
                        self.player?.volume = 1.0
                        
                        // Prevent player from pausing when app goes to background
                        self.player?.preventsDisplaySleepDuringVideoPlayback = true
                        
                        // Set up remote command center
                        self.setupRemoteCommandCenter()
                        
                        // Time observer is set up in setupTimeObserver()
                        
                        // Update now playing info when item is ready
                        NotificationCenter.default.addObserver(
                            forName: .AVPlayerItemNewErrorLogEntry,
                            object: playerItem,
                            queue: .main
                        ) { _ in
                            self.updateNowPlayingInfo()
                        }
                        
                        // Observe when video ends to dismiss player
                        NotificationCenter.default.addObserver(
                            forName: .AVPlayerItemDidPlayToEndTime,
                            object: playerItem,
                            queue: .main
                        ) { _ in
                            print("Video ended, dismissing player")
                            self.player?.pause()
                            self.stopPlayerImmediately()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                self.dismiss()
                            }
                        }
                        
                        // Update now playing info when item status changes
                        let playerObserver = PlayerObserver()
                        playerObserver.onStatusChange = {
                            self.updateNowPlayingInfo()
                        }
                        self.observer = playerObserver
                        playerItem.addObserver(playerObserver, forKeyPath: "status", options: [.new], context: nil)
                        self.observerAdded = true
                        
                        // Initial now playing info
                        self.updateNowPlayingInfo()
                        
                        // Observe player rate to auto-resume if paused
                        self.observePlayerRate()
                        
                        // Set up time observer for scrubber
                        self.setupTimeObserver()
                        
                        // Start thumbnail update timer
                        self.startThumbnailUpdateTimer()
                        
                        // Get duration
                        let durationSeconds = playerItem.duration.seconds
                        if durationSeconds.isFinite {
                            self.duration = durationSeconds
                        }
                        
                        self.player?.play()
                        self.isPlaying = true
                        self.wasPlayingBeforeBackground = true
                    }
                } else {
                    // Failed to load video URL
                    print("Failed to load video URL for: \(assetIdentifier)")
                }
            }
        } else {
            // Use the URL directly
            let url = video.url
            let playerItem = AVPlayerItem(url: url)
            self.playerItem = playerItem
            player = AVPlayer(playerItem: playerItem)
            
            // Register with shared manager to ensure only one video plays at a time
            VideoPlayerManager.shared.setCurrentPlayer(player)
            
            // Configure player for background playback
            player?.automaticallyWaitsToMinimizeStalling = false
            player?.allowsExternalPlayback = true // Allow AirPlay
            
            // Ensure audio plays even when silent switch is on
            player?.isMuted = false
            player?.volume = 1.0
            
            // Prevent player from pausing when app goes to background
            player?.preventsDisplaySleepDuringVideoPlayback = true
            
            // Set up remote command center
            setupRemoteCommandCenter()
            
            // Time observer is set up in setupTimeObserver()
            
            // Update now playing info when item is ready
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemNewErrorLogEntry,
                object: playerItem,
                queue: .main
            ) { _ in
                self.updateNowPlayingInfo()
            }
            
            // Observe when video ends to dismiss player
            NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: playerItem,
                queue: .main
            ) { _ in
                print("Video ended, dismissing player")
                self.player?.pause()
                self.stopPlayerImmediately()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.dismiss()
                }
            }
            
            // Update now playing info when item status changes
            let playerObserver = PlayerObserver()
            playerObserver.onStatusChange = {
                self.updateNowPlayingInfo()
            }
            self.observer = playerObserver
            playerItem.addObserver(playerObserver, forKeyPath: "status", options: [.new], context: nil)
            self.observerAdded = true
            
            // Initial now playing info
            updateNowPlayingInfo()
            
            // Observe player rate to auto-resume if paused
            observePlayerRate()
            
            // Set up time observer for scrubber
            setupTimeObserver()
            
            // Start thumbnail update timer
            startThumbnailUpdateTimer()
            
            // Get duration
            let durationSeconds = playerItem.duration.seconds
            if durationSeconds.isFinite {
                self.duration = durationSeconds
            }
            
            player?.play()
            isPlaying = true
            wasPlayingBeforeBackground = true
        }
    }
    
    private func setupTimeObserver() {
        guard let player = player else { return }
        
        let interval = CMTime(seconds: 0.1, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            // Don't update if dragging or seeking
            guard !self.isDragging && !self.isSeeking else { return }
            self.currentTime = time.seconds
            
            // Update duration if needed
            if let playerItem = self.playerItem, playerItem.duration.isValid && !playerItem.duration.isIndefinite {
                self.duration = playerItem.duration.seconds
            }
            
            // Update playing state
            self.isPlaying = player.rate > 0
        }
    }
    
    private func togglePlayPause() {
        guard let player = player else { return }

        print("🎮 Toggle play/pause: current state isPlaying=\(isPlaying)")

        if isPlaying {
            print("⏸️ User pausing playback")
            player.pause()
            isPlaying = false
            wasPlayingBeforeBackground = false
            userIntentionallyPaused = true // User explicitly paused
        } else {
            print("▶️ User resuming playback")
            // Ensure audio is unmuted before playing
            player.isMuted = false
            player.volume = 1.0
            player.play()
            isPlaying = true
            wasPlayingBeforeBackground = true
            userIntentionallyPaused = false // User explicitly played
        }
        updateNowPlayingInfo()
    }
    
    private func seekToTime(_ time: Double) {
        guard let player = player else { return }

        let seekTime = CMTime(seconds: time, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
            if completed {
                // Don't update currentTime here - it's already set optimistically
                // Wait a moment for the player to fully update before allowing time observer to resume
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.isDragging = false
                    self.isSeeking = false
                }
                self.updateNowPlayingInfo()
            }
        }
    }

    private func skipBackward(minutes: Int) {
        guard let player = player else { return }
        
        let currentTime = player.currentTime()
        let skipInterval = CMTime(seconds: Double(minutes * 60), preferredTimescale: currentTime.timescale)
        var newTime = CMTimeSubtract(currentTime, skipInterval)
        
        // Ensure we don't go before the start
        if CMTimeCompare(newTime, CMTime.zero) < 0 {
            newTime = CMTime.zero
        }
        
        // Get video duration to ensure we don't skip past the end
        if let playerItem = playerItem {
            let duration = playerItem.duration
            if duration.isValid && !duration.isIndefinite {
                // Snap to nearest 15-minute notch
                let newTimeSeconds = max(newTime.seconds, 0)
                let snappedSeconds = round(newTimeSeconds / 900) * 900 // Round to nearest 15 minutes
                let finalTime = max(snappedSeconds, 0)
                
                let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
                let seekTimeSeconds = seekTime.seconds
                
                // Animate the circle to the new position
                isSeeking = true
                withAnimation(.easeOut(duration: 0.3)) {
                    self.currentTime = seekTimeSeconds
                }
                
                player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                    if completed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            self.isSeeking = false
                        }
                        self.updateNowPlayingInfo()
                    }
                }
            } else {
                // Snap to nearest 15-minute notch
                let newTimeSeconds = max(newTime.seconds, 0)
                let snappedSeconds = round(newTimeSeconds / 900) * 900 // Round to nearest 15 minutes
                let finalTime = max(snappedSeconds, 0)
                
                let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
                let seekTimeSeconds = seekTime.seconds
                
                // Animate the circle to the new position
                isSeeking = true
                withAnimation(.easeOut(duration: 0.3)) {
                    self.currentTime = seekTimeSeconds
                }
                
                player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                    if completed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            self.isSeeking = false
                        }
                        self.updateNowPlayingInfo()
                    }
                }
            }
        } else {
            // Snap to nearest 15-minute notch
            let newTimeSeconds = max(newTime.seconds, 0)
            let snappedSeconds = round(newTimeSeconds / 900) * 900 // Round to nearest 15 minutes
            let finalTime = max(snappedSeconds, 0)
            
            let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
            let seekTimeSeconds = seekTime.seconds
            
            // Animate the circle to the new position
            isSeeking = true
            withAnimation(.easeOut(duration: 0.3)) {
                self.currentTime = seekTimeSeconds
            }

            player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                if completed {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        self.isSeeking = false
                    }
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    private func skipForward(minutes: Int) {
        guard let player = player else { return }
        
        let currentTime = player.currentTime()
        let currentTimeSeconds = currentTime.seconds
        let skipInterval = CMTime(seconds: Double(minutes * 60), preferredTimescale: currentTime.timescale)
        var newTime = CMTimeAdd(currentTime, skipInterval)
        
        // Get video duration to check if skip would go past the end
        if let playerItem = playerItem {
            let duration = playerItem.duration
            if duration.isValid && !duration.isIndefinite {
                let durationSeconds = duration.seconds
                
                // Calculate the target time after skipping
                let targetTimeSeconds: Double
                if minutes == 15 || minutes == 30 {
                    // For 15m and 30m buttons, snap to nearest 15-minute notch
                    let newTimeSeconds = newTime.seconds
                    let snappedSeconds = round(newTimeSeconds / 900) * 900 // Round to nearest 15 minutes
                    targetTimeSeconds = min(snappedSeconds, durationSeconds)
                } else {
                    // For 1m button, skip exactly the requested amount
                    targetTimeSeconds = min(newTime.seconds, durationSeconds)
                }
                
                // Check if the skip would go past the end (or reach the end)
                // If we're already at or past the target time, or if target time >= duration, skip to next video
                let timeRemaining = durationSeconds - currentTimeSeconds
                let skipAmount = Double(minutes * 60)
                
                if timeRemaining <= skipAmount || targetTimeSeconds >= durationSeconds {
                    // Skip would go past the end, so skip to next video
                    onVideoEnd()
                    return
                }
                
                // Normal skip - seek to the target time
                let seekTime = CMTime(seconds: targetTimeSeconds, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
                let seekTimeSeconds = seekTime.seconds
                
                // Animate the circle to the new position
                isSeeking = true
                withAnimation(.easeOut(duration: 0.3)) {
                    self.currentTime = seekTimeSeconds
                }

                player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                    if completed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            self.isSeeking = false
                        }
                        self.updateNowPlayingInfo()
                    }
                }
            } else {
                // Duration not available, proceed with normal skip
                let finalTime: Double
                if minutes == 15 || minutes == 30 {
                    let snappedSeconds = round(newTime.seconds / 900) * 900
                    finalTime = snappedSeconds
                } else {
                    finalTime = newTime.seconds
                }
                
                let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
                let seekTimeSeconds = seekTime.seconds
                
                isSeeking = true
                withAnimation(.easeOut(duration: 0.3)) {
                    self.currentTime = seekTimeSeconds
                }
                
                player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                    if completed {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            self.isSeeking = false
                        }
                        self.updateNowPlayingInfo()
                    }
                }
            }
        } else {
            // No player item, proceed with normal skip
            let finalTime: Double
            if minutes == 15 || minutes == 30 {
                let snappedSeconds = round(newTime.seconds / 900) * 900
                finalTime = snappedSeconds
            } else {
                finalTime = newTime.seconds
            }
            
            let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
            let seekTimeSeconds = seekTime.seconds
            
            isSeeking = true
            withAnimation(.easeOut(duration: 0.3)) {
                self.currentTime = seekTimeSeconds
            }
            
            player.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero) { completed in
                if completed {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        self.isSeeking = false
                    }
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    private func loadVideoURL(for identifier: String) async -> URL? {
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = fetchResult.firstObject else {
            print("Asset not found for identifier: \(identifier)")
            return nil
        }

        var videoURL: URL?
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic // Use automatic for faster initial load
        
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            PHImageManager.default().requestAVAsset(
                forVideo: asset,
                options: options
            ) { avAsset, _, info in
                if let info = info {
                    if let error = info[PHImageErrorKey] as? Error {
                        print("Error loading video: \(error.localizedDescription)")
                    }
                }
                
                if let urlAsset = avAsset as? AVURLAsset {
                    videoURL = urlAsset.url
                    print("Successfully loaded video URL: \(urlAsset.url)")
                } else {
                    print("Failed to get URL from AVAsset")
                }
                
                continuation.resume()
            }
        }
        
        return videoURL
    }

    // MARK: - Bookmark Functions

    private func updateBookmarkState() {
        isBookmarked = bookmarkManager.hasBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime)
    }
}

#Preview {
    VideoPlayerView()
}
