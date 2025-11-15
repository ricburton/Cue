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
    
    private var trackIdentifier: String {
        "soundcloud_\(track.id)"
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

                // Content - constrained to screen
                VStack(spacing: 16) {
                    Spacer()

                    // Artwork - square, centered
                    if let artwork = artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 240, height: 240)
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
                            .frame(width: 240, height: 240)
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

                    // Bookmark controls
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
                        onSkipForward: { minutes in
                            skipForward(minutes: minutes)
                        }
                    )
                    .padding(.bottom, 20)

                    Spacer()
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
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
            restorePlaybackProgress()
        }
        .onDisappear {
            savePlaybackProgress()
            stopPlayer()
        }
        .onChange(of: currentTime) { oldValue, newValue in
            updateBookmarkState()
            // Auto-save progress every 10 seconds
            if Int(newValue) % 10 == 0 && Int(newValue) != Int(oldValue) {
                savePlaybackProgress()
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
        let commandCenter = MPRemoteCommandCenter.shared()
        
        commandCenter.playCommand.isEnabled = true
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.isEnabled = true
        
        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: 900)]
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: 900)]
        
        commandCenter.playCommand.addTarget { _ in
            // Note: Actual playback controlled by SoundCloud widget
            self.isPlaying = true
            self.updateNowPlayingInfo()
            return .success
        }

        commandCenter.pauseCommand.addTarget { _ in
            // Note: Actual playback controlled by SoundCloud widget
            self.isPlaying = false
            self.updateNowPlayingInfo()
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
        
        updateNowPlayingInfo()
    }
    
    private func updateNowPlayingInfo() {
        var nowPlayingInfo = [String: Any]()
        nowPlayingInfo[MPMediaItemPropertyTitle] = track.title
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

        SoundCloudWidgetView.holder.webView?.evaluateJavaScript(javascript) { result, error in
            if let error = error {
                print("❌ Play/Pause error: \(error)")
            } else {
                DispatchQueue.main.async {
                    self.isPlaying.toggle()
                    self.updateNowPlayingInfo()
                    print("✅ \(self.isPlaying ? "Playing" : "Paused")")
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
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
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
        let totalSeconds = Int(timestamp)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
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