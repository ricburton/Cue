//
//  SoundCloudPlayerView.swift
//  Cue
//
//  Audio player for SoundCloud tracks
//

import SwiftUI
import AVFoundation
import MediaPlayer
import WebKit

struct SoundCloudPlayerView: View {
    let track: SoundCloudTrack
    let allTracks: [SoundCloudTrack]
    let onDismiss: () -> Void
    let onTrackChange: ((SoundCloudTrack) -> Void)?

    @StateObject private var service = SoundCloudService.shared
    @StateObject private var bookmarkManager = BookmarkManager.shared
    @State private var player: AVPlayer?
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isDragging = false
    @State private var artwork: UIImage?
    @State private var isBookmarked = false
    @State private var longPressedBookmarkId: UUID?
    @State private var stateCheckTimer: Timer?
    @State private var hideBookmarkControlsOnRestore = false
    @State private var isTrackFavorited = false
    @State private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private var trackIdentifier: String {
        "soundcloud_\(track.id)"
    }

    private var currentTrackIndex: Int? {
        allTracks.firstIndex(where: { $0.id == track.id })
    }

    private var hasPreviousTrack: Bool {
        guard let index = currentTrackIndex else { return false }
        return index > 0
    }

    private var hasNextTrack: Bool {
        guard let index = currentTrackIndex else { return false }
        return index < allTracks.count - 1
    }
    
    // Helper to detect landscape orientation
    private func isLandscape(geometry: GeometryProxy) -> Bool {
        geometry.size.width > geometry.size.height
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // Background
                Color.black.ignoresSafeArea()

                if let artwork = artwork {
                    Image(uiImage: artwork)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .blur(radius: 50)
                        .opacity(0.3)
                        .ignoresSafeArea()
                } else {
                    LinearGradient(
                        gradient: Gradient(colors: [
                            Color.orange.opacity(0.3),
                            Color.black.opacity(0.8)
                        ]),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                }

                // Content - conditional layout based on orientation
                if isLandscape(geometry: geometry) {
                    // LANDSCAPE LAYOUT: HStack with artwork/widget on left, controls on right
                    HStack(spacing: 0) {
                        // Left side: Artwork and widget (65% width)
                        VStack(spacing: 12) {
                            Spacer()

                            // Artwork - smaller for landscape
                            if let artwork = artwork {
                                Image(uiImage: artwork)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 140, height: 140)
                                    .cornerRadius(12)
                                    .shadow(color: .black.opacity(0.3), radius: 10, x: 0, y: 5)
                            } else {
                                RoundedRectangle(cornerRadius: 12)
                                    .fill(
                                        LinearGradient(
                                            gradient: Gradient(colors: [
                                                Color.orange.opacity(0.4),
                                                Color.orange.opacity(0.2)
                                            ]),
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 140, height: 140)
                            }

                            // Track info - compact
                            VStack(spacing: 4) {
                                Text(track.title)
                                    .font(.subheadline)
                                    .foregroundColor(.white)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(maxWidth: geometry.size.width * 0.60)

                                Text(track.user?.username ?? "Unknown Artist")
                                    .font(.caption)
                                    .foregroundColor(.white.opacity(0.7))
                                    .lineLimit(1)
                            }

                            // SoundCloud Widget
                            SoundCloudWidgetView(track: track, isPlaying: $isPlaying, currentTime: $currentTime)
                                .frame(width: geometry.size.width * 0.65, height: 166)

                            Spacer()
                        }
                        .frame(width: geometry.size.width * 0.65)

                        // Right side: Controls column (35% width)
                        VStack(spacing: 8) {
                            // Bookmark controls - hide on auto-restore
                            if !hideBookmarkControlsOnRestore {
                                BookmarkControls(
                                    videoIdentifier: trackIdentifier,
                                    currentTime: currentTime,
                                    isBookmarked: isBookmarked,
                                    hasNextBookmark: bookmarkManager.nextBookmark(videoIdentifier: trackIdentifier, afterTimestamp: currentTime) != nil,
                                    hasPreviousBookmark: bookmarkManager.previousBookmark(videoIdentifier: trackIdentifier, beforeTimestamp: currentTime) != nil,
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
                            }

                            // Bookmarks list - vertical scrolling for landscape
                            if !bookmarkManager.bookmarks(for: trackIdentifier).isEmpty {
                                ScrollView(.vertical, showsIndicators: false) {
                                    VStack(spacing: 8) {
                                        ForEach(bookmarkManager.bookmarks(for: trackIdentifier)) { bookmark in
                                            Button(action: {
                                                if longPressedBookmarkId == bookmark.id {
                                                    withAnimation {
                                                        longPressedBookmarkId = nil
                                                    }
                                                } else {
                                                    seekWidgetTo(bookmark.timestamp)
                                                }
                                            }) {
                                                ZStack {
                                                    HStack(spacing: 6) {
                                                        Image(systemName: "heart.fill")
                                                            .foregroundColor(.red)
                                                            .font(.caption2)
                                                        Text(formatTimestamp(bookmark.timestamp))
                                                            .font(.caption2)
                                                            .foregroundColor(.white)
                                                    }
                                                    .padding(6)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 6)
                                                            .fill(.ultraThinMaterial)
                                                    )

                                                    if longPressedBookmarkId == bookmark.id {
                                                        Image(systemName: "xmark.circle.fill")
                                                            .font(.callout)
                                                            .foregroundColor(.white)
                                                            .background(
                                                                Circle()
                                                                    .fill(Color.red)
                                                                    .frame(width: 20, height: 20)
                                                            )
                                                            .offset(x: 30, y: -12)
                                                            .onTapGesture {
                                                                withAnimation {
                                                                    longPressedBookmarkId = nil
                                                                }
                                                                bookmarkManager.removeBookmark(bookmark)
                                                                updateBookmarkState()
                                                            }
                                                    }
                                                }
                                            }
                                            .onLongPressGesture(minimumDuration: 0.5) {
                                                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                                    longPressedBookmarkId = bookmark.id
                                                }
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                }
                                .frame(maxHeight: 120)
                            }

                            Spacer()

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
                            .padding(.bottom, 20)
                        }
                        .frame(width: geometry.size.width * 0.35)
                        .padding(.horizontal, 12)
                    }
                } else {
                    // PORTRAIT LAYOUT: Original VStack layout
                    VStack(spacing: 16) {
                    Spacer()

                    // Artwork - square, centered
                    if let artwork = artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 200, height: 200)
                            .cornerRadius(12)
                            .shadow(color: .black.opacity(0.3), radius: 10, x: 0, y: 5)
                    } else {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(colors: [
                                        Color.orange.opacity(0.4),
                                        Color.orange.opacity(0.2)
                                    ]),
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 200, height: 200)
                    }

                    // Track info - constrained width
                    VStack(spacing: 6) {
                        Text(track.title)
                            .font(.headline)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .frame(maxWidth: geometry.size.width - 40)

                        Text(track.user?.username ?? "Unknown Artist")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.7))
                            .lineLimit(1)
                    }

                    // SoundCloud Widget - constrained to screen width
                    SoundCloudWidgetView(track: track, isPlaying: $isPlaying, currentTime: $currentTime)
                        .frame(width: geometry.size.width, height: 166)

                    // Bookmark controls - hide on auto-restore
                    if !hideBookmarkControlsOnRestore {
                        BookmarkControls(
                            videoIdentifier: trackIdentifier,
                            currentTime: currentTime,
                            isBookmarked: isBookmarked,
                            hasNextBookmark: bookmarkManager.nextBookmark(videoIdentifier: trackIdentifier, afterTimestamp: currentTime) != nil,
                            hasPreviousBookmark: bookmarkManager.previousBookmark(videoIdentifier: trackIdentifier, beforeTimestamp: currentTime) != nil,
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
                        .padding(.horizontal, 20)
                    }

                    // Bookmarks list - show all bookmarks for this track
                    if !bookmarkManager.bookmarks(for: trackIdentifier).isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(bookmarkManager.bookmarks(for: trackIdentifier)) { bookmark in
                                    Button(action: {
                                        if longPressedBookmarkId == bookmark.id {
                                            // Cancel delete mode
                                            withAnimation {
                                                longPressedBookmarkId = nil
                                            }
                                        } else {
                                            // Seek to bookmark
                                            seekWidgetTo(bookmark.timestamp)
                                        }
                                    }) {
                                        ZStack {
                                            VStack(spacing: 4) {
                                                Image(systemName: "heart.fill")
                                                    .foregroundColor(.red)
                                                    .font(.caption)
                                                Text(formatTimestamp(bookmark.timestamp))
                                                    .font(.caption2)
                                                    .foregroundColor(.white)
                                            }
                                            .padding(8)
                                            .background(
                                                RoundedRectangle(cornerRadius: 8)
                                                    .fill(.ultraThinMaterial)
                                            )

                                            // Delete button overlay
                                            if longPressedBookmarkId == bookmark.id {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.title2)
                                                    .foregroundColor(.white)
                                                    .background(
                                                        Circle()
                                                            .fill(Color.red)
                                                            .frame(width: 28, height: 28)
                                                    )
                                                    .offset(x: 20, y: -20)
                                                    .onTapGesture {
                                                        withAnimation {
                                                            longPressedBookmarkId = nil
                                                        }
                                                        bookmarkManager.removeBookmark(bookmark)
                                                        updateBookmarkState()
                                                    }
                                            }
                                        }
                                    }
                                    .onLongPressGesture(minimumDuration: 0.5) {
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                            longPressedBookmarkId = bookmark.id
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                        .frame(height: 60)
                    }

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
                    .padding(.bottom, 20)

                    Spacer()
                    }
                }
            }
        }
        .statusBar(hidden: true)
        .gesture(
            DragGesture(minimumDistance: 50)
                .onEnded { value in
                    if value.translation.height > 100 {
                        stopPlayer()
                        onDismiss()
                    }
                }
        )
        .onAppear {
            setupPlayer()
            loadArtwork()
            updateBookmarkState()

            // Check if we should restore from app termination
            if let state = PlaybackStateManager.shared.getLastPlaybackState(),
               state.source == .soundcloud,
               state.identifier == String(track.id) {
                print("🎯 Restoring SoundCloud playback: \(track.title) at \(state.position)s")

                // Hide bookmark controls on auto-restore
                hideBookmarkControlsOnRestore = true

                // Show bookmark controls again after 5 seconds
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                    self.hideBookmarkControlsOnRestore = false
                }

                // Update UI immediately
                currentTime = state.position

                // Wait for widget to load, then seek and play
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    let timeInMilliseconds = Int(state.position * 1000)

                    // Seek and play in one combined operation
                    let javascript = """
                    widget.seekTo(\(timeInMilliseconds));
                    widget.play();
                    """

                    print("▶️ Seeking to \(Int(state.position))s and auto-playing")
                    SoundCloudWidgetView.holder.webView?.evaluateJavaScript(javascript) { result, error in
                        if let error = error {
                            print("❌ Restore error: \(error)")
                        } else {
                            print("✅ Restored to \(Int(state.position))s and started playing")
                        }
                    }
                }
            } else {
                // Fall back to bookmark-based progress restoration (within-session)
                restorePlaybackProgress()
            }

            startStateChecker()
        }
        .onDisappear {
            savePlaybackProgress()
            stopPlayer()
            stateCheckTimer?.invalidate()
            stateCheckTimer = nil
        }
        .onChange(of: currentTime) { oldValue, newValue in
            updateBookmarkState()

            // Save playback state for restoration after app termination
            // Only save if actively playing - don't save paused state
            PlaybackStateManager.shared.saveSoundCloudPlayback(
                track: track,
                position: newValue,
                isPlaying: isPlaying
            )

            // Auto-save progress every 10 seconds
            if Int(newValue) % 10 == 0 && Int(newValue) != Int(oldValue) {
                savePlaybackProgress()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            // Save playback state immediately when going to background
            PlaybackStateManager.shared.saveImmediately()
            print("💾 Saved SoundCloud playback state on background")
            // Start background task to keep audio playing
            if isPlaying {
                backgroundTask = UIApplication.shared.beginBackgroundTask {
                    UIApplication.shared.endBackgroundTask(backgroundTask)
                    backgroundTask = .invalid
                }
                print("SoundCloud: Started background task for audio playback")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // End background task when returning to foreground
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTask = .invalid
                print("SoundCloud: Ended background task")
            }
        }
    }
    
    // MARK: - Player Setup
    
    private func setupPlayer() {
        // Use SoundCloud widget for playback since direct streaming is no longer available
        duration = track.durationInSeconds
        print("🎵 Setting up SoundCloud widget for: \(track.title)")
        setupRemoteControls()
    }

    private func startStateChecker() {
        // Periodically verify widget state matches our local state
        stateCheckTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
            SoundCloudWidgetView.holder.webView?.evaluateJavaScript("""
                widget.isPaused(function(isPaused) {
                    window.webkit.messageHandlers.playStateUpdate.postMessage(!isPaused);
                });
            """) { _, error in
                if let error = error {
                    print("⚠️ State check failed: \(error)")
                }
            }
        }
    }
    
    private func setupTimeObserver() {
        guard let player = player else { return }
        
        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            guard !isDragging else { return }
            currentTime = time.seconds
        }
    }
    
    private func loadArtwork() {
        Task {
            if let loadedArtwork = await service.fetchArtwork(for: track) {
                await MainActor.run {
                    self.artwork = loadedArtwork
                    updateNowPlayingInfo()
                }
            }
        }
    }
    
    private func setupRemoteControls() {
        // Ensure audio session is active for background playback
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            print("SoundCloud: Audio session activated for background playback")
        } catch {
            print("SoundCloud: Failed to activate audio session: \(error)")
        }

        let commandCenter = MPRemoteCommandCenter.shared()

        // Remove any existing targets first
        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.togglePlayPauseCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)

        commandCenter.playCommand.isEnabled = true
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.isEnabled = true

        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: 300), NSNumber(value: 900)]  // 5 and 15 minutes
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: 300), NSNumber(value: 900)]  // 5 and 15 minutes

        commandCenter.playCommand.addTarget { _ in
            self.togglePlayPause()
            return .success
        }

        commandCenter.pauseCommand.addTarget { _ in
            self.togglePlayPause()
            return .success
        }

        commandCenter.togglePlayPauseCommand.addTarget { _ in
            self.togglePlayPause()
            return .success
        }

        commandCenter.skipForwardCommand.addTarget { _ in
            self.skipForward(minutes: 15)
            return .success
        }

        commandCenter.skipBackwardCommand.addTarget { _ in
            self.skipBackward(minutes: 15)
            return .success
        }

        // Next/Previous buttons skip 5 minutes (for car, AirPods, remote)
        commandCenter.nextTrackCommand.addTarget { _ in
            self.skipForward(minutes: 5)
            return .success
        }

        commandCenter.previousTrackCommand.addTarget { _ in
            self.skipBackward(minutes: 5)
            return .success
        }

        updateNowPlayingInfo()
    }
    
    private func updateNowPlayingInfo() {
        var nowPlayingInfo = [String: Any]()
        nowPlayingInfo[MPMediaItemPropertyTitle] = "Cue - \(track.title)"
        nowPlayingInfo[MPMediaItemPropertyArtist] = track.user?.username ?? "Unknown Artist"
        nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        
        if let artwork = artwork {
            let artworkImage = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
            nowPlayingInfo[MPMediaItemPropertyArtwork] = artworkImage
        }
        
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }
    
    // MARK: - Playback Controls
    
    private func togglePlayPause() {
        // Toggle the SoundCloud widget using JavaScript
        let javascript = isPlaying ? "widget.pause();" : "widget.play();"

        print("🎮 SoundCloud toggle: \(isPlaying ? "Pausing" : "Playing")")

        SoundCloudWidgetView.holder.webView?.evaluateJavaScript(javascript) { result, error in
            if let error = error {
                print("❌ Play/Pause error: \(error)")
                // On error, try to recover by checking actual widget state
                SoundCloudWidgetView.holder.webView?.evaluateJavaScript("widget.isPaused(function(paused) { window.webkit.messageHandlers.playStateUpdate.postMessage(!paused); });") { _, _ in }
            } else {
                // Don't manually toggle isPlaying - let the widget event handler update it
                // This prevents race conditions between manual toggle and widget events
                print("✅ Widget command sent successfully")

                // Update Now Playing Info after a brief delay to let widget state settle
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    private func seekToTime(_ time: Double) {
        // Note: We update currentTime binding which can be used by widget
        isDragging = false
        updateNowPlayingInfo()
    }

    private func skipForward(minutes: Int) {
        let newTime = min(currentTime + Double(minutes * 60), duration)
        seekWidgetTo(newTime)
    }

    private func skipBackward(minutes: Int) {
        let newTime = max(currentTime - Double(minutes * 60), 0)
        seekWidgetTo(newTime)
    }

    // MARK: - Track Navigation

    private func navigateToPreviousTrack() {
        guard let index = currentTrackIndex, index > 0 else { return }
        let previousTrack = allTracks[index - 1]
        stopPlayer()
        onTrackChange?(previousTrack)
    }

    private func navigateToNextTrack() {
        guard let index = currentTrackIndex, index < allTracks.count - 1 else { return }
        let nextTrack = allTracks[index + 1]
        stopPlayer()
        onTrackChange?(nextTrack)
    }

    private func toggleTrackFavorite() {
        isTrackFavorited.toggle()
        // TODO: Persist favorite state if needed
    }

    private func seekWidgetTo(_ timeInSeconds: Double) {
        // Seek the SoundCloud widget using JavaScript
        let timeInMilliseconds = Int(timeInSeconds * 1000)
        let javascript = "widget.seekTo(\(timeInMilliseconds));"

        SoundCloudWidgetView.holder.webView?.evaluateJavaScript(javascript) { result, error in
            if let error = error {
                print("❌ Seek error: \(error)")
            } else {
                print("✅ Seeked to \(Int(timeInSeconds))s")
            }
        }
    }
    
    private func stopPlayer() {
        player?.pause()
        player = nil

        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.togglePlayPauseCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil

        // End background task if running
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    // MARK: - Bookmarks
    
    private func updateBookmarkState() {
        isBookmarked = bookmarkManager.hasBookmark(videoIdentifier: trackIdentifier, timestamp: currentTime)
    }
    
    private func toggleBookmark() {
        if isBookmarked {
            bookmarkManager.removeBookmark(videoIdentifier: trackIdentifier, timestamp: currentTime)
        } else {
            bookmarkManager.addBookmark(videoIdentifier: trackIdentifier, timestamp: currentTime)
        }
        updateBookmarkState()
    }
    
    private func navigateToPreviousBookmark() {
        guard let bookmark = bookmarkManager.previousBookmark(videoIdentifier: trackIdentifier, beforeTimestamp: currentTime) else {
            return
        }
        seekWidgetTo(bookmark.timestamp)
    }

    private func navigateToNextBookmark() {
        guard let bookmark = bookmarkManager.nextBookmark(videoIdentifier: trackIdentifier, afterTimestamp: currentTime) else {
            return
        }
        seekWidgetTo(bookmark.timestamp)
    }

    // MARK: - Playback Progress

    private func savePlaybackProgress() {
        bookmarkManager.savePlaybackProgress(videoIdentifier: trackIdentifier, timestamp: currentTime)
        print("💾 Saved progress: \(Int(currentTime))s for \(track.title)")
    }

    private func restorePlaybackProgress() {
        let savedProgress = bookmarkManager.getPlaybackProgress(videoIdentifier: trackIdentifier)
        if savedProgress > 5.0 {
            currentTime = savedProgress
            print("⏮️ Restored progress: \(Int(savedProgress))s for \(track.title)")
        }
    }

    private func formatTimestamp(_ timestamp: TimeInterval) -> String {
        // Round to nearest minute
        let totalMinutes = Int((timestamp + 30) / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0 && minutes > 0 {
            return "\(hours)h \(minutes)m"
        } else if hours > 0 {
            return "\(hours)h"
        } else {
            return "\(max(1, minutes))m"
        }
    }
}

// MARK: - SoundCloud Widget WebView
struct SoundCloudWidgetView: UIViewRepresentable {
    let track: SoundCloudTrack
    @Binding var isPlaying: Bool
    @Binding var currentTime: Double
    @State private var needsReload = false

    // Store reference to webView for seeking
    class WebViewHolder {
        weak var webView: WKWebView?
    }
    static let holder = WebViewHolder()

    func makeCoordinator() -> Coordinator {
        Coordinator(isPlaying: $isPlaying, currentTime: $currentTime, track: track)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsAirPlayForMediaPlayback = true

        // Add message handlers to receive updates from JavaScript
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "positionUpdate")
        contentController.add(context.coordinator, name: "playStateUpdate")
        configuration.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.navigationDelegate = context.coordinator

        // Store reference for seeking and reload handling
        SoundCloudWidgetView.holder.webView = webView
        context.coordinator.webView = webView

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // Only load if not already loaded (prevent refreshing)
        if context.coordinator.hasLoaded {
            return
        }
        context.coordinator.loadHTML(in: webView)
    }

    class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        @Binding var isPlaying: Bool
        @Binding var currentTime: Double
        let track: SoundCloudTrack
        var hasLoaded = false
        weak var webView: WKWebView?

        init(isPlaying: Binding<Bool>, currentTime: Binding<Double>, track: SoundCloudTrack) {
            _isPlaying = isPlaying
            _currentTime = currentTime
            self.track = track
            super.init()

            // Listen for app coming to foreground
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(appWillEnterForeground),
                name: UIApplication.willEnterForegroundNotification,
                object: nil
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc func appWillEnterForeground() {
            // Check if webView content is visible/loaded
            // If not, reload it
            print("🔄 App entering foreground - checking SoundCloud widget state")
            webView?.evaluateJavaScript("document.getElementById('sc-widget') != null") { result, error in
                if let hasWidget = result as? Bool, !hasWidget {
                    print("⚠️ SoundCloud widget missing - reloading")
                    self.hasLoaded = false
                    if let webView = self.webView {
                        self.loadHTML(in: webView)
                    }
                }
            }
        }

        func loadHTML(in webView: WKWebView) {
            guard !hasLoaded else { return }
            hasLoaded = true

            print("📻 Loading SoundCloud widget for track: \(track.title)")

            // Build SoundCloud widget HTML with Widget API integration
            let trackURL = track.permalinkURL ?? ""
            let html = """
            <!DOCTYPE html>
            <html>
            <head>
                <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
                <style>
                    body { margin: 0; padding: 0; background: transparent; }
                    iframe { border: none; }
                </style>
                <script src="https://w.soundcloud.com/player/api.js"></script>
            </head>
            <body>
                <iframe id="sc-widget" width="100%" height="166" scrolling="no" frameborder="no" allow="autoplay"
                    src="https://w.soundcloud.com/player/?url=\(trackURL)&color=%23ff5500&auto_play=true&hide_related=true&show_comments=false&show_user=false&show_reposts=false&show_teaser=false&visual=false&show_artwork=false"></iframe>

                <script>
                    var widget = SC.Widget('sc-widget');

                    // Send position updates every second
                    setInterval(function() {
                        widget.getPosition(function(position) {
                            // Convert milliseconds to seconds
                            var positionSeconds = position / 1000;
                            window.webkit.messageHandlers.positionUpdate.postMessage(positionSeconds);
                        });
                    }, 1000);

                    // Track play/pause state
                    widget.bind(SC.Widget.Events.PLAY, function() {
                        console.log('Playing');
                        window.webkit.messageHandlers.playStateUpdate.postMessage(true);
                    });

                    widget.bind(SC.Widget.Events.PAUSE, function() {
                        console.log('Paused');
                        window.webkit.messageHandlers.playStateUpdate.postMessage(false);
                    });

                    widget.bind(SC.Widget.Events.FINISH, function() {
                        console.log('Finished');
                        window.webkit.messageHandlers.playStateUpdate.postMessage(false);
                    });
                </script>
            </body>
            </html>
            """

            webView.loadHTMLString(html, baseURL: URL(string: "https://w.soundcloud.com"))
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "positionUpdate", let position = message.body as? Double {
                DispatchQueue.main.async {
                    self.currentTime = position
                }
            } else if message.name == "playStateUpdate", let playing = message.body as? Bool {
                DispatchQueue.main.async {
                    self.isPlaying = playing
                    print("📻 Play state changed: \(playing ? "Playing" : "Paused")")
                }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            print("✅ SoundCloud widget loaded")
        }
    }
}