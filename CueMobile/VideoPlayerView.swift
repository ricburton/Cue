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

    func stopCurrentPlayer(_ expected: AVPlayer?) {
        guard currentPlayer === expected else { return }
        currentPlayer?.pause()
        currentPlayer?.replaceCurrentItem(with: nil)
        currentPlayer = nil
    }
}

struct VideoPlayerView: View {
    @ObservedObject private var library = VideoPlayerViewModel.shared
    @State private var selectedVideo: VideoItem?
    @State private var isDismissing = false
    @State private var selectedQueue: [VideoItem] = []

    let showAllVideosOnOpen: Bool
    @Binding var shouldRestorePlayback: Bool
    @Binding var restoredState: PlaybackState?

    init(showAllVideosOnOpen: Bool = false, shouldRestorePlayback: Binding<Bool> = .constant(false), restoredState: Binding<PlaybackState?> = .constant(nil)) {
        self.showAllVideosOnOpen = showAllVideosOnOpen
        self._shouldRestorePlayback = shouldRestorePlayback
        self._restoredState = restoredState
    }

    var body: some View {
        PhotoVideoLibraryView(library: library, showAllVideosOnOpen: showAllVideosOnOpen, previewsEnabled: selectedVideo == nil) { video, queue in
            selectedQueue = queue
            selectedVideo = video
        }
            .fullScreenCover(item: $selectedVideo) { video in
                VideoPlayerExpandedView(
                    video: video,
                    isDismissing: $isDismissing,
                    onDismiss: {
                        selectedVideo = nil
                        isDismissing = false
                        if CuePlaybackFocus.current == .photos { PlaybackStateManager.shared.clearState() }
                    },
                    onVideoEnd: { finished in
                        let queue = selectedQueue
                        guard let current = queue.firstIndex(where: { $0.id == finished.id }),
                              queue.count > 1 else { return }
                        selectedVideo = queue[(current + 1) % queue.count]
                    }
                )
            }
            .onAppear { restoreIfAvailable() }
            .onChange(of: library.photos) { restoreIfAvailable() }
            .onChange(of: shouldRestorePlayback) { restoreIfAvailable() }
    }

    private var playbackQueue: [VideoItem] {
        let downloaded = Set(library.saved.map(\.id))
        return library.saved + library.photos.filter { !downloaded.contains($0.id) }
    }

    private func restoreIfAvailable() {
        guard shouldRestorePlayback, let state = restoredState, state.source == .video,
              let video = playbackQueue.first(where: { $0.id == state.identifier }) else { return }
        selectedQueue = playbackQueue
        selectedVideo = video
        shouldRestorePlayback = false
    }
}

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
                guard let newPlayer = player else { return }
                if playerLayer == nil {
                    let layer = AVPlayerLayer(player: newPlayer)
                    layer.videoGravity = .resizeAspect
                    self.layer.addSublayer(layer)
                    playerLayer = layer

                    // Create mask layer for rounded corners
                    let mask = CAShapeLayer()
                    mask.fillRule = .evenOdd
                    layer.mask = mask
                    maskLayer = mask
                } else {
                    playerLayer?.player = newPlayer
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
                guard let newPlayer = player else { return }
                if playerLayer == nil {
                    // Create player layer
                    let layer = AVPlayerLayer(player: newPlayer)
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
                    playerLayer?.player = newPlayer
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
    @Binding var isDismissing: Bool
    let onDismiss: () -> Void
    let onVideoEnd: (VideoItem) -> Void
    @State private var player: AVPlayer?
    @State private var playerItem: AVPlayerItem?
    @State private var timeObserver: Any?
    @State private var statusObservation: NSKeyValueObservation?
    @State private var rateObserver: NSKeyValueObservation?
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isDragging = false
    @State private var isSeeking = false
    @State private var wasPlayingBeforeBackground = false
    @State private var userPausedFromLockScreen = false
    @State private var userIntentionallyPaused = false // Track explicit user pause to prevent auto-resume conflicts
    @State private var thumbnailUpdateTimer: Timer?
    @State private var currentThumbnail: UIImage?
    @State private var playerOpacity: Double = 0
    @State private var isInterrupted = false
    @State private var photoRequest: PHImageRequestID?
    @State private var loadToken: UUID?
    @State private var ownsPlayback = false
    @State private var itemObservers: [NSObjectProtocol] = []
    @State private var remoteTargets: [(MPRemoteCommand, Any)] = []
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

    // Computed property to determine if device is in landscape orientation
    private func isLandscape(geometry: GeometryProxy) -> Bool {
        geometry.size.width > geometry.size.height
    }

    var body: some View {
        GeometryReader { screenGeometry in
            ZStack {
                // Blurred background
                if let bgPlayer = player {
                    BlurredBackgroundVideoView(player: bgPlayer)
                        .ignoresSafeArea()
                } else {
                    // Fallback blur background
                    Color.black
                        .ignoresSafeArea()
                }

                // Video player and controls - conditional layout based on orientation
                if isLandscape(geometry: screenGeometry) {
                    // LANDSCAPE LAYOUT: Fullscreen video with minimal overlay controls
                    ZStack {
                        // Full-screen video player
                        if loadingError == nil, let videoPlayer = player {
                            CustomVideoPlayerView(player: videoPlayer)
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

                        // Overlay controls at bottom
                        VStack {
                            Spacer()

                            // Playback controls - compact horizontal layout
                            HStack(spacing: 24) {
                                // Skip backward
                                Button(action: { skipBackward(minutes: 1) }) {
                                    Image(systemName: "gobackward.60")
                                        .font(.system(size: 24, weight: .medium))
                                        .foregroundColor(.white)
                                }

                                // Play/Pause
                                Button(action: { togglePlayPause() }) {
                                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 32, weight: .medium))
                                        .foregroundColor(.white)
                                }

                                // Skip forward
                                Button(action: { skipForward(minutes: 1) }) {
                                    Image(systemName: "goforward.60")
                                        .font(.system(size: 24, weight: .medium))
                                        .foregroundColor(.white)
                                }
                            }
                            .padding(.horizontal, 40)
                            .padding(.vertical, 16)
                            .background(
                                Capsule()
                                    .fill(.ultraThinMaterial)
                                    .opacity(0.8)
                            )
                            .padding(.bottom, 20)
                        }
                    }
                    .ignoresSafeArea()
                } else {
                    // PORTRAIT LAYOUT: Original VStack layout
                    VStack(spacing: 0) {
                        // Video player container
                        ZStack {
                            if loadingError == nil, let videoPlayer = player {
                                CustomVideoPlayerView(player: videoPlayer)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .padding(.top, 8)  // Ensure video doesn't hit dynamic island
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

                        // Playback controls
                        AudioPlayerControls(
                            isPlaying: isPlaying,
                            onPlayPause: {
                                togglePlayPause()
                            },
                            onSkipBackward: { minutes in
                                skipBackward(minutes: minutes)
                            },
                            onSkipForward: { minutes in
                                skipForward(minutes: minutes)
                            }
                        )
                        .padding(.horizontal, 20)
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
        .overlay(alignment: .topLeading) {
            HStack(spacing: 10) {
                Button {
                    stopPlayerImmediately()
                    onDismiss()
                } label: {
                    Image(systemName: "chevron.down").font(.headline)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close video")
                VStack(alignment: .leading, spacing: 2) {
                    Text(video.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text("\(formatDuration(currentTime)) / \(formatDuration(video.duration))")
                        .font(.caption.monospacedDigit())
                        .accessibilityIdentifier("photo.playbackTime")
                }
                .padding(.trailing, 12)
            }
            .foregroundStyle(.white)
            .background(.black.opacity(0.65), in: Capsule())
            .padding(.horizontal, 12)
        }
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

        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
            if ownsPlayback { handleAudioSessionInterruption(notification: $0) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) {
            if ownsPlayback { handleAudioSessionRouteChange(notification: $0) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cuePlaybackFocusChanged)) { notice in
            guard let source = notice.object as? String, source != CuePlaybackFocus.Source.photos.rawValue else { return }
            ownsPlayback = false
            userIntentionallyPaused = true
            wasPlayingBeforeBackground = false
            player?.pause()
            isPlaying = false
            removeRemoteTargets()
            stopThumbnailUpdateTimer()
            if let photoRequest {
                loadToken = nil
                PHImageManager.default().cancelImageRequest(photoRequest)
                self.photoRequest = nil
                isLoadingVideo = false
                loadingError = "Playback paused while another source is playing."
            }
        }
        .onChange(of: currentTime) { _, _ in
            // Update bookmark state when time changes
            updateBookmarkState()
        }
        .onDisappear {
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
                    startPlayback()
                    self.isPlaying = true
                }
            }
        }
    }

    private func stopPlayerImmediately() {
        loadToken = nil
        if let photoRequest { PHImageManager.default().cancelImageRequest(photoRequest) }
        photoRequest = nil
        itemObservers.forEach(NotificationCenter.default.removeObserver)
        itemObservers.removeAll()
        statusObservation?.invalidate()
        statusObservation = nil

        if let player = self.player {
            player.pause()
            player.rate = 0.0
            player.replaceCurrentItem(with: nil)
        }

        VideoPlayerManager.shared.stopCurrentPlayer(player)

        if let timeObserver = self.timeObserver {
            self.player?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }

        self.rateObserver?.invalidate()
        self.rateObserver = nil

        self.thumbnailUpdateTimer?.invalidate()
        self.thumbnailUpdateTimer = nil

        removeRemoteTargets()
        if ownsPlayback { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        ownsPlayback = false
        self.wasPlayingBeforeBackground = false
        self.userPausedFromLockScreen = false
        self.userIntentionallyPaused = false
        self.isInterrupted = false
        self.playerItem = nil
        self.player = nil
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
                        startPlayback()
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
            userIntentionallyPaused = true
            wasPlayingBeforeBackground = false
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
                        if self.ownsPlayback && player.rate == 0 &&
                           !self.userPausedFromLockScreen &&
                           !self.userIntentionallyPaused {
                            print("▶️ Executing auto-resume")
                            startPlayback()
                        }
                    }
                }
            }
        }
    }

    private func addRemoteTarget(_ command: MPRemoteCommand, action: @escaping @MainActor (MPRemoteCommandEvent) -> Void) {
        let target = command.addTarget { @Sendable event in
            Task { @MainActor in
                guard ownsPlayback, CuePlaybackFocus.current == .photos, player != nil else { return }
                action(event)
                updateNowPlayingInfo()
            }
            return .success
        }
        remoteTargets.append((command, target))
    }

    private func removeRemoteTargets() {
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets.removeAll()
    }

    private func startPlayback() {
        guard let player else { return }
        CuePlaybackFocus.claim(.photos)
        if !ownsPlayback {
            ownsPlayback = true
            setupRemoteCommandCenter()
        }
        userIntentionallyPaused = false
        wasPlayingBeforeBackground = true
        player.play()
        isPlaying = true
    }

    private func setupRemoteCommandCenter() {
        let commandCenter = MPRemoteCommandCenter.shared()

        removeRemoteTargets()

        commandCenter.playCommand.isEnabled = true
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.stopCommand.isEnabled = true

        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: 300), NSNumber(value: 900)]  // 5 and 15 minutes
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: 300), NSNumber(value: 900)]  // 5 and 15 minutes

        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.isEnabled = true

        addRemoteTarget(commandCenter.playCommand) { _ in
            userPausedFromLockScreen = false
            isInterrupted = false
            startPlayback()
        }
        let pause: @MainActor (MPRemoteCommandEvent) -> Void = { _ in
            userPausedFromLockScreen = true
            userIntentionallyPaused = true
            wasPlayingBeforeBackground = false
            player?.pause()
            isPlaying = false
        }
        addRemoteTarget(commandCenter.pauseCommand, action: pause)
        addRemoteTarget(commandCenter.stopCommand, action: pause)
        addRemoteTarget(commandCenter.togglePlayPauseCommand) { _ in
            togglePlayPause()
            userPausedFromLockScreen = !isPlaying
        }
        addRemoteTarget(commandCenter.skipForwardCommand) { event in
            let seconds = (event as? MPSkipIntervalCommandEvent)?.interval ?? 300
            seekToTime(min(duration, currentTime + seconds))
        }
        addRemoteTarget(commandCenter.skipBackwardCommand) { event in
            let seconds = (event as? MPSkipIntervalCommandEvent)?.interval ?? 300
            seekToTime(max(0, currentTime - seconds))
        }
        addRemoteTarget(commandCenter.nextTrackCommand) { _ in skipForward(minutes: 5) }
        addRemoteTarget(commandCenter.previousTrackCommand) { _ in skipBackward(minutes: 5) }
    }

    private func updateNowPlayingInfo() {
        guard ownsPlayback else { return }
        guard let player = player, let playerItem = playerItem else { return }
        guard playerItem.status == .readyToPlay else { return }

        var nowPlayingInfo = [String: Any]()
        nowPlayingInfo[MPMediaItemPropertyTitle] = "Cue - \(video.name)"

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

        // Update artwork every 30 seconds for lock screen display
        thumbnailUpdateTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { _ in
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
        if player != nil { stopPlayerImmediately() }
        isLoadingVideo = true
        loadingError = nil
        let token = UUID()
        loadToken = token
        CuePlaybackFocus.claim(.photos)
        if video.url.isFileURL {
            configurePlayer(AVPlayerItem(url: video.url))
            return
        }
        guard let asset = PhotoVideoAssets.asset(assetIdentifier) else {
            isLoadingVideo = false
            loadingError = "This video is no longer accessible in Photos."
            return
        }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        photoRequest = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { @Sendable item, info in
            let message = (info?[PHImageErrorKey] as? Error)?.localizedDescription
            Task { @MainActor in
                guard loadToken == token else { return }
                photoRequest = nil
                guard let item else {
                    isLoadingVideo = false
                    loadingError = message ?? "Photos couldn’t open this video. Check your connection and try again."
                    return
                }
                configurePlayer(item)
            }
        }
    }

    private func configurePlayer(_ item: AVPlayerItem) {
        playerItem = item
        let nextPlayer = AVPlayer(playerItem: item)
        player = nextPlayer
        VideoPlayerManager.shared.setCurrentPlayer(nextPlayer)
        nextPlayer.allowsExternalPlayback = true
        nextPlayer.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        nextPlayer.preventsDisplaySleepDuringVideoPlayback = true
        duration = video.duration
        statusObservation = item.observe(\.status, options: [.initial, .new]) { @Sendable item, _ in
            Task { @MainActor in
                guard self.playerItem === item else { return }
                if item.status == .failed {
                    self.isLoadingVideo = false
                    self.loadingError = item.error?.localizedDescription ?? "Couldn’t play this video."
                    self.userIntentionallyPaused = true
                    self.wasPlayingBeforeBackground = false
                    self.player?.pause()
                    self.isPlaying = false
                }
                self.updateNowPlayingInfo()
            }
        }
        let ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { _ in
            Task { @MainActor in
                guard playerItem === item, ownsPlayback else { return }
                stopPlayerImmediately()
                onDismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { onVideoEnd(video) }
            }
        }
        itemObservers.append(ended)
        observePlayerRate()
        setupTimeObserver()
        isLoadingVideo = false
        if let state = PlaybackStateManager.shared.getLastPlaybackState(), state.source == .video,
           state.identifier == assetIdentifier, state.position.isFinite, state.position >= 0 {
            let position = min(state.position, video.duration)
            nextPlayer.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            currentTime = position
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
            startPlayback()
            updateNowPlayingInfo()
            startThumbnailUpdateTimer()
        } catch {
            loadingError = error.localizedDescription
        }
    }

    private func setupTimeObserver() {
        guard let player = player else { return }

        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            guard !self.isDragging && !self.isSeeking else { return }
            self.currentTime = time.seconds

            if let playerItem = self.playerItem, playerItem.duration.isValid && !playerItem.duration.isIndefinite {
                self.duration = playerItem.duration.seconds
            }

            self.isPlaying = player.rate > 0

            if self.ownsPlayback, let assetIdentifier = self.video.assetIdentifier {
                PlaybackStateManager.shared.saveVideoPlayback(
                    assetIdentifier: assetIdentifier,
                    position: time.seconds,
                    isPlaying: self.isPlaying
                )
            }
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
            startPlayback()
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
        let newTime = CMTimeAdd(currentTime, skipInterval)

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

    private func updateBookmarkState() {
        isBookmarked = bookmarkManager.hasBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime)
    }

    private func toggleBookmark() {
        guard currentTime.isFinite, currentTime >= 0 else { return }
        if isBookmarked {
            bookmarkManager.removeBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime)
        } else {
            bookmarkManager.addBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime)
        }
        updateBookmarkState()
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
