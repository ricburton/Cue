//
//  VideoPlayerView.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI
import Combine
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
        // A video takes over from a mix still playing in the background.
        if player != nil { NowPlayingSession.shared.stop() }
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

    func isCurrentPlayer(_ player: AVPlayer) -> Bool {
        currentPlayer === player
    }

    @discardableResult
    func stopCurrentPlayer(ifMatching player: AVPlayer) -> Bool {
        guard currentPlayer === player else { return false }
        stopCurrentPlayer()
        return true
    }
}

struct VideoPlayerView: View {
    @ObservedObject private var viewModel: VideoPlayerViewModel
    @State private var selectedVideo: VideoItem?
    @State private var pendingRestorationID: UUID?
    @State private var showVideoPicker = false
    @State private var showPlusButton = true
    @State private var isDismissing = false
    @Namespace private var videoNamespace

    @Binding var shouldRestorePlayback: Bool
    @Binding var restoredState: PlaybackState?

    init(viewModel: VideoPlayerViewModel = VideoPlayerViewModel(), shouldRestorePlayback: Binding<Bool> = .constant(false), restoredState: Binding<PlaybackState?> = .constant(nil)) {
        self.viewModel = viewModel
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
                            .onAppear {
                                print("📹 VideoPlayerView: Showing 'No videos selected' screen")
                            }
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
                        .onAppear {
                            print("📹 VideoPlayerView: Showing loading indicator (isLoading=\(viewModel.isLoading), count=\(viewModel.videos.count))")
                        }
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
                                        height: itemHeight,
                                        isCovered: selectedVideo != nil
                                    ) {
                                        selectVideo(video)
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
                            self.selectVideo(nil)
                            self.isDismissing = false
                            // Show plus button immediately when dismissed
                            self.showPlusButton = true
                            // Clear playback state - user manually dismissed
                            PlaybackStateManager.shared.clearState()
                            print("🗑️ Cleared playback state on user dismiss")
                        },
                        onVideoEnd: { currentVideo in
                            guard CuePreferences.autoplayNext else { return }
                            // Find current video index
                            if let currentIndex = viewModel.videos.firstIndex(where: { $0.id == currentVideo.id }) {
                                // Get next video index (loop back to start if last)
                                let nextIndex = (currentIndex + 1) % viewModel.videos.count
                                self.selectVideo(viewModel.videos[nextIndex])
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
            .onChange(of: shouldRestorePlayback) { _, shouldRestore in
                if shouldRestore, !viewModel.isLoading, let state = restoredState, state.source == .video {
                    restoreVideoPlayback(state: state)
                }
            }
            .onAppear {
                if shouldRestorePlayback, !viewModel.isLoading, let state = restoredState, state.source == .video {
                    restoreVideoPlayback(state: state)
                }
            }
        }
    }

    private func selectVideo(_ video: VideoItem?) {
        // A user's selection, dismissal, or advancing player supersedes a queued restore.
        pendingRestorationID = nil
        restoredState = nil
        shouldRestorePlayback = false
        selectedVideo = video
    }

    private func restoreVideoPlayback(state: PlaybackState) {
        // Find the video with the matching asset identifier
        guard let video = viewModel.videos.first(where: { $0.assetIdentifier == state.identifier || $0.id == state.identifier }) else {
            print("⚠️ Could not find video with identifier: \(state.identifier)")
            if !state.identifier.hasPrefix("catalog:") { shouldRestorePlayback = false }
            return
        }

        print("✅ Restoring video playback: \(video.name) at \(state.position)s")

        // Consume once even when shared-library loading and restoration arrive together.
        shouldRestorePlayback = false
        let restorationID = UUID()
        pendingRestorationID = restorationID
        let selectedID = selectedVideo?.id
        // Select the video to start playback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            // ContentView clears this state when a library selection or deep link wins.
            // A later restore or local player action must also invalidate this callback.
            guard self.pendingRestorationID == restorationID,
                  let currentState = self.restoredState,
                  currentState.source == state.source,
                  currentState.identifier == state.identifier,
                  currentState.timestamp == state.timestamp,
                  currentState.position == state.position,
                  currentState.wasPlaying == state.wasPlaying,
                  self.selectedVideo?.id == selectedID else { return }
            self.pendingRestorationID = nil
            self.selectedVideo = video
            self.shouldRestorePlayback = false

            // Hide plus button during auto-restore
            self.showPlusButton = false

            // The VideoPlayerExpandedView will seek to the position when it appears
        }
    }
}

// ShimmerView struct removed - no longer using gradients

/// Caps how many grid previews decode at once (long mixes are often 4K).
@MainActor
final class GridPreviewSlots {
    static let shared = GridPreviewSlots()
    private let limit = 6
    private var active = Set<String>()
    /// Fires when a slot frees so cells that missed out can start.
    let released = PassthroughSubject<Void, Never>()

    func acquire(_ id: String) -> Bool {
        if active.contains(id) { return true }
        guard active.count < limit else { return false }
        active.insert(id)
        return true
    }

    func release(_ id: String) {
        if active.remove(id) != nil { released.send() }
    }
}

struct VideoThumbnailView: View {
    let video: VideoItem
    let width: CGFloat
    let height: CGFloat
    /// The full-screen player is drawn over the grid; covered cells must not keep decoding.
    var isCovered = false
    let onTap: () -> Void
    @State private var shouldLoadVideoPreview = false
    @State private var previewURL: URL?
    @State private var isPlayingPreview = false
    @State private var previewPlayer: AVPlayer?
    @State private var loopObserver: NSObjectProtocol?
    @State private var generationTask: Task<Void, Never>?
    /// A ready preview that couldn't get a decode slot; started when one frees.
    @State private var waitingPreviewURL: URL?
    /// Background audio keeps the app running; muted previews must not decode off screen.
    @Environment(\.scenePhase) private var scenePhase
    /// Live flag for escaping callbacks: `isCovered` and `scenePhase` are copied into a
    /// closure's view value and go stale, but @State storage is shared.
    @State private var previewAllowed = true

    var body: some View {
        Button(action: onTap) {
            ZStack {
                // Show static thumbnail first (immediate display)
                if let item = video.catalogItem {
                    CatalogArtworkView(item: item, refresh: 0)
                        .frame(width: width, height: height)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if let thumbnail = video.thumbnail {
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

                // Playing video preview overlay
                if isPlayingPreview, let player = previewPlayer {
                    VideoPreviewPlayerView(player: player)
                        .frame(width: width, height: height)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }

            }
            .frame(width: width, height: height)
            .overlay(alignment: .bottomLeading) {
                if let item = video.catalogItem {
                    Text(item.title)
                        .font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .lineLimit(2).multilineTextAlignment(.leading)
                        .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.black.opacity(0.68))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) { LocalMediaBadge(video: video).padding(6) }
            .contentShape(Rectangle())
            .onAppear {
                previewAllowed = !isCovered && scenePhase == .active
                guard video.catalogItem == nil else { return }
                shouldLoadVideoPreview = true
                if !isCovered { loadAndPlayPreview() }
            }
            .onDisappear {
                shouldLoadVideoPreview = false
                stopPreview()
            }
            .onChange(of: isCovered) { _, covered in
                previewAllowed = !covered && scenePhase == .active
                if covered { stopPreview() }
                else if shouldLoadVideoPreview { loadAndPlayPreview() }
            }
            .onChange(of: scenePhase) { _, phase in
                previewAllowed = phase == .active && !isCovered
                if phase != .active { stopPreview() }
                else if shouldLoadVideoPreview, !isCovered { loadAndPlayPreview() }
            }
            .onReceive(GridPreviewSlots.shared.released) {
                if let url = waitingPreviewURL, shouldLoadVideoPreview, !isCovered, !isPlayingPreview { startPlaying(url: url) }
            }
        }
        .buttonStyle(PlainButtonStyle())
        .accessibilityLabel(video.catalogItem?.title ?? video.name)
        .accessibilityIdentifier("video.item.\(video.id)")
    }

    private func loadAndPlayPreview() {
        guard let assetIdentifier = video.assetIdentifier ?? (video.url.scheme == "placeholder" ? video.id : nil) else {
            return
        }


        // Check if preview already exists AND file actually exists on disk
        if let url = VideoPreviewCache.shared.getPreviewURL(for: assetIdentifier),
           FileManager.default.fileExists(atPath: url.path) {
            startPlaying(url: url)
        } else {
            // Generate preview in background with cancellation support
            generatePreview(for: assetIdentifier)
        }
    }

    private func generatePreview(for assetIdentifier: String) {
        generationTask = Task { @MainActor in
            await withCheckedContinuation { continuation in
                VideoPreviewCache.shared.generatePreview(for: assetIdentifier) { [self] url in
                    continuation.resume()
                    // Check if task was cancelled or view disappeared
                    guard !Task.isCancelled, self.shouldLoadVideoPreview else {
                        return
                    }
                    guard let url = url else {
                        return
                    }
                    self.startPlaying(url: url)
                }
            }
        }
    }

    private func startPlaying(url: URL) {
        // Verify file exists before trying to play
        guard FileManager.default.fileExists(atPath: url.path) else {
            // Try to regenerate the preview
            if let assetIdentifier = video.assetIdentifier ?? (video.url.scheme == "placeholder" ? video.id : nil) {
                // Delete the broken cache entry and regenerate
                VideoPreviewCache.shared.deletePreview(for: assetIdentifier)
                generatePreview(for: assetIdentifier)
            }
            return
        }

        // Don't restart if already playing
        guard !isPlayingPreview, previewAllowed, shouldLoadVideoPreview else { return }
        guard GridPreviewSlots.shared.acquire(video.id) else { waitingPreviewURL = url; return }
        waitingPreviewURL = nil

        let player = CuePlaybackPlayer(url: url)
        player.isMuted = true
        player.actionAtItemEnd = .none

        // Loop the preview - store observer for cleanup
        let observer = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
            queue: .main
        ) { [weak player] _ in
            player?.seek(to: .zero)
            player?.play()
        }
        self.loopObserver = observer

        self.previewPlayer = player
        self.previewURL = url

        // Start playback first, then animate in
        player.play()

        withAnimation(.easeIn(duration: 0.3)) {
            self.isPlayingPreview = true
        }
    }

    private func stopPreview() {
        // Cancel any pending preview generation
        generationTask?.cancel()
        generationTask = nil

        // Remove notification observer to prevent memory leak
        if let observer = loopObserver {
            NotificationCenter.default.removeObserver(observer)
            loopObserver = nil
        }

        // Stop and release player
        previewPlayer?.pause()
        previewPlayer = nil
        previewURL = nil
        isPlayingPreview = false
        waitingPreviewURL = nil
        GridPreviewSlots.shared.release(video.id)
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

// Video preview player view for thumbnail playback
struct VideoPreviewPlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PreviewPlayerUIView {
        let view = PreviewPlayerUIView()
        view.player = player
        return view
    }

    func updateUIView(_ uiView: PreviewPlayerUIView, context: Context) {
        uiView.player = player
    }

    class PreviewPlayerUIView: UIView {
        private var playerLayer: AVPlayerLayer?

        var player: AVPlayer? {
            didSet {
                guard let newPlayer = player else { return }
                if playerLayer == nil {
                    let layer = AVPlayerLayer(player: newPlayer)
                    layer.videoGravity = .resizeAspectFill
                    self.layer.addSublayer(layer)
                    playerLayer = layer
                } else {
                    playerLayer?.player = newPlayer
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            playerLayer?.frame = bounds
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
    let allVideos: [VideoItem]
    let namespace: Namespace.ID
    @Binding var isDismissing: Bool
    let onDismiss: () -> Void
    let onVideoEnd: (VideoItem) -> Void
    var isExperiment = false
    var experimentStyle: Binding<VideoExperimentStyle>?
    /// Switches the experiment to another mix after saving this one's position.
    var onSelectVideo: ((VideoItem) -> Void)? = nil
    // Library presents a native cover; it owns the slide and final removal.
    var usesSystemDismissal = false
    /// Block-based observers must be removed by token (`removeObserver(self)` does nothing for a
    /// struct), or every open leaks handlers that keep old player state alive.
    @State private var sessionObservers = NotificationObserverBag()
    @State private var itemObservers = NotificationObserverBag()
    @State private var dismissalRequested = false
    @State private var player: AVPlayer?
    @State private var catalogPreparationTask: Task<Void, Never>?
    @State private var preparationGeneration = UUID()
    @State private var preparationWatchdog: Task<Void, Never>?
    @State private var playerItem: AVPlayerItem?
    @State private var timeObserver: Any?
    @State private var observer: PlayerObserver?
    @State private var observerAdded = false
    @State private var rateObserver: NSKeyValueObservation?
    @State private var isPlaying = false
    @State private var showTracklistImport = false
    @State private var trackID: TrackIDState?
    @State private var trackIDTask: Task<Void, Never>?
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isDragging = false
    @State private var isSeeking = false
    @State private var retryStatusObserver: NSKeyValueObservation?
    @State private var retrySeekPosition: Double?
    @State private var retryGeneration = UUID()
    @State private var seekWatchdog: Task<Void, Never>?
    @State private var seekError: String?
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
    @State private var setupTask: Task<Void, Never>?
    @State private var setupGeneration = UUID()
    @State private var seekGeneration = UUID()
    @State private var isVisible = false

    // Bookmark state
    @StateObject private var bookmarkManager = BookmarkManager.shared
    @State private var isBookmarked = false
    @State private var hideBookmarkControlsOnRestore = false
    private let bookmarkSegmentDuration: TimeInterval = 300

    // Computed property for asset identifier
    private var assetIdentifier: String {
        video.assetIdentifier ?? video.id
    }

    // MARK: - Track ID

    /// "What's this track?" on the video's saved file at the playhead (as in the audio player).
    private func identifyVideoTrack() {
        let localURL = video.catalogItem.map { CatalogMediaTransfer.shared.localURL(for: $0) }
            ?? (player?.currentItem?.asset as? AVURLAsset)?.url
        guard let url = localURL, url.isFileURL else {
            showVideoTrackID(.message("Only videos saved on this iPhone can be identified."), for: 4)
            return
        }
        let time = currentTime
        trackIDTask?.cancel()
        trackID = .listening
        trackIDTask = Task {
            let outcome = await TrackIdentifier.identify(url: url, at: time)
            guard !Task.isCancelled else { return }
            switch outcome {
            case .match(let match): showVideoTrackID(.found(match, at: time), for: 20)
            case .noMatch: showVideoTrackID(.message("No match here. Try again in a moment."), for: 4)
            case .serviceUnavailable: showVideoTrackID(.message("Track ID needs ShazamKit switched on for Cue."), for: 5)
            case .failed(let reason): showVideoTrackID(.message(reason), for: 4)
            }
        }
    }

    private func showVideoTrackID(_ state: TrackIDState, for seconds: Double) {
        trackIDTask?.cancel()
        trackID = state
        trackIDTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, trackID == state else { return }
            trackID = nil
        }
    }

    private func dismissVideoTrackID() {
        trackIDTask?.cancel()
        trackID = nil
    }

    /// Hearts the point and names it after the track (never replacing a name you gave).
    private func saveIdentifiedVideoTrack() {
        guard case .found(let match, let time) = trackID else { return }
        let identifier = video.catalogItem?.libraryID ?? assetIdentifier
        let moment = bookmarkManager.addBookmark(videoIdentifier: identifier, timestamp: time)
        let existing = moment.flatMap { bookmarkManager.name(for: $0) }
        if let moment, existing == nil {
            bookmarkManager.setName([match.artist, match.title].compactMap { $0 }.joined(separator: " – "), for: moment)
        }
        updateBookmarkState()
        if let existing { showVideoTrackID(.message("Already saved here as “\(existing)”"), for: 3) } else { dismissVideoTrackID() }
    }

    /// Where the current track ends (the next named moment), for the sleep timer's "End of This Track".
    private var videoTrackEnd: (identifier: String, time: TimeInterval)? {
        let identifier = video.catalogItem?.libraryID ?? assetIdentifier
        return bookmarkManager.namedMoments(for: identifier)
            .first { $0.moment.timestamp > currentTime + 1 }
            .map { (identifier, $0.moment.timestamp) }
    }

    /// Named moments as a tracklist: the one playing now, tap for the list (as in the audio player).
    private var videoTracklistMenu: some View {
        let identifier = video.catalogItem?.libraryID ?? assetIdentifier
        let tracklist = bookmarkManager.namedMoments(for: identifier)
        let now = tracklist.last { $0.moment.timestamp <= currentTime + 0.5 }
        return Menu {
            ForEach(tracklist, id: \.moment.id) { entry in
                Button { seekToTime(entry.moment.timestamp) } label: {
                    if entry.moment.id == now?.moment.id {
                        Label("\(MiniPlayerView.clock(entry.moment.timestamp))  \(entry.name)", systemImage: "checkmark")
                    } else {
                        Text("\(MiniPlayerView.clock(entry.moment.timestamp))  \(entry.name)")
                    }
                }
            }
            Divider()
            if let text = bookmarkManager.tracklistText(videoIdentifier: identifier, title: video.catalogItem?.title ?? video.name) {
                ShareLink(item: text) { Label("Share Tracklist", systemImage: "square.and.arrow.up") }
            }
            Button { showTracklistImport = true } label: { Label("Paste Tracklist…", systemImage: "list.bullet.clipboard") }
            if bookmarkManager.momentCount(for: identifier) >= 2 {
                if HighlightsMode.shared.isOn(for: identifier) {
                    Button { HighlightsMode.shared.stop() } label: { Label("Stop Highlights", systemImage: "sparkles") }
                } else {
                    Button {
                        if let start = HighlightsMode.shared.start(identifier: identifier, at: currentTime) { seekToTime(start) }
                    } label: { Label("Play Highlights (45 s of each moment)", systemImage: "sparkles") }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: HighlightsMode.shared.isOn(for: identifier) ? "sparkles" : "music.note")
                Text(now?.name ?? (HighlightsMode.shared.isOn(for: identifier) ? "Highlights" : "Tracklist")).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Capsule().fill(.ultraThinMaterial).opacity(0.8))
            .frame(maxWidth: 220, alignment: .leading)
        }
        .accessibilityLabel(now.map { "Now playing: \($0.name). Tracklist" } ?? "Tracklist")
    }

    /// Sound Check volume for this video (catalog mixes are measured under their catalog ID).
    private var soundCheckVolume: Float {
        SoundCheck.volume(for: video.catalogItem?.libraryID ?? assetIdentifier)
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
        Group {
            if isExperiment {
                VideoExperimentPlayerLayout(
                    style: experimentStyle ?? .constant(.tiles),
                    video: video,
                    player: player,
                    duration: duration,
                    currentTime: currentTime,
                    isPlaying: isPlaying,
                    isLoading: isLoadingVideo,
                    loadingError: loadingError,
                    bookmarks: bookmarkManager.bookmarks(for: assetIdentifier),
                    onSeek: { timestamp in
                        isSeeking = true
                        currentTime = timestamp
                        seekToTime(timestamp)
                    },
                    onPlayPause: togglePlayPause,
                    onToggleBookmark: {
                        if bookmarkManager.hasBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime) {
                            bookmarkManager.removeBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime)
                        } else {
                            bookmarkManager.addBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime)
                        }
                        updateBookmarkState()
                    },
                    onDeleteBookmark: { bookmarkManager.removeBookmark($0) },
                    onRetry: {
                        retryCatalogPlayback()
                    },
                    onChooseMix: {
                        saveVideoPlaybackState()
                        PlaybackStateManager.shared.saveImmediately()
                        stopPlayerImmediately()
                        onDismiss()
                    },
                    library: allVideos,
                    onSelectVideo: { next in
                        guard next.id != video.id else { return }
                        saveVideoPlaybackState()
                        PlaybackStateManager.shared.saveImmediately()
                        stopPlayerImmediately()
                        onSelectVideo?(next)
                    }
                )
                .statusBar(hidden: true)
                .toolbar(.visible, for: .tabBar)
            } else {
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
                        if let videoPlayer = player {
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
                                    retryCatalogPlayback()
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
                        ZStack(alignment: .bottom) {
                            if let videoPlayer = player {
                                CustomVideoPlayerView(player: videoPlayer)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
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
                                        retryCatalogPlayback()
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
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .overlay(alignment: .topTrailing) {
                            if player != nil {
                                HStack(spacing: 8) {
                                    RoutePickerButton()
                                        .frame(width: 44, height: 44)
                                        .background(Circle().fill(.ultraThinMaterial).opacity(0.6))
                                        .accessibilityLabel("Play on another device")
                                    SleepTimerButton(trackEnd: videoTrackEnd)
                                }
                                .padding(.top, 16)
                                .padding(.trailing, 12)
                            }
                        }
                        .overlay(alignment: .topLeading) {
                            if player != nil {
                                // Below the Dynamic Island row: the tracklist chip and Track ID.
                                HStack(spacing: 8) {
                                    Button { identifyVideoTrack() } label: {
                                        Image(systemName: "shazam.logo")
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.9))
                                            .frame(width: 36, height: 36)
                                            .background(Circle().fill(.ultraThinMaterial).opacity(0.8))
                                    }
                                    .accessibilityLabel("What's this track?")
                                    videoTracklistMenu
                                }
                                .padding(.top, 72).padding(.leading, 16)
                            }
                        }
                        .overlay(alignment: .top) {
                            if let trackID {
                                TrackIDBanner(state: trackID, onSave: saveIdentifiedVideoTrack) { dismissVideoTrackID() }
                                    .padding(.horizontal, 16)
                                    .padding(.top, 120)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }
                        }
                        .animation(.spring(duration: 0.3), value: trackID)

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

                        VStack(spacing: 12) {
                            SynchronizedScrubbersView(
                                imageSource: video.imageSource,
                                duration: duration > 0 ? duration : video.duration,
                                currentTime: $currentTime,
                                bookmarks: bookmarkManager.bookmarks(for: assetIdentifier),
                                expandedForLongMix: (duration > 0 ? duration : video.duration) >= 14_400,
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
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 12)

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
                            },
                            isBookmarked: hideBookmarkControlsOnRestore ? nil : isBookmarked,
                            onToggleBookmark: hideBookmarkControlsOnRestore ? nil : {
                                toggleBookmark()
                            }
                        )
                        .padding(.horizontal, 8)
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
                    // Keep the full video visible for the cover's downward slide.
                    guard !usesSystemDismissal, !dismissalRequested else { return }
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
                    guard !dismissalRequested else { return }
                    // Only dismiss on primarily vertical drags
                    let isVerticalDrag = abs(value.translation.height) > abs(value.translation.width)

                    if usesSystemDismissal {
                        if value.translation.height > 100 && isVerticalDrag {
                            dismissUsingSystemTransition()
                        }
                        return
                    }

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
            }
        }
        .onReceive(CatalogMediaTransfer.shared.$states) { states in
            guard !dismissalRequested else { return }
            if let item = video.catalogItem, states[item.id]?.phase == .saving,
               player?.currentItem?.status == .failed {
                retryCatalogPlayback()
            }
        }
        .onAppear {
            // Start playing immediately
            isVisible = true
            setupPlayer()

            // Initialize bookmark state
            updateBookmarkState()

            // Fade in everything together
            playerOpacity = 0
            withAnimation(.easeOut(duration: 0.3)) {
                playerOpacity = 1.0
            }

            // Add interruption notification observers
            sessionObservers.removeAll()
            sessionObservers.add(NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: .main
            ) { [self] notification in
                handleAudioSessionInterruption(notification: notification)
            })

            // Add route change notification observer for Bluetooth connection changes
            sessionObservers.add(NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: nil,
                queue: .main
            ) { [self] notification in
                handleAudioSessionRouteChange(notification: notification)
            })
        }
        .onChange(of: currentTime) { _, _ in
            // Update bookmark state when time changes
            updateBookmarkState()
        }
        .overlay(alignment: .top) {
            if let seekError, loadingError == nil {
                HStack(spacing: 12) {
                    Text(seekError).font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 4)
                    Button("Retry") { retryCatalogPlayback() }
                        .font(.system(size: 14, weight: .semibold))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .padding(.horizontal, 12)
                .foregroundColor(.white)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                .padding(.top, 64)
            }
        }
        .onChange(of: isPlaying) { _, _ in saveVideoPlaybackState() }
        .onDisappear {
            if isExperiment, canSaveVideoPosition {
                saveVideoPlaybackState()
                PlaybackStateManager.shared.saveImmediately()
            }
            isVisible = false
            // Remove notification observers
            sessionObservers.removeAll()
            
            stopPlayerImmediately()
            print("VideoPlayerExpandedView disappeared - stopped playback")
        }
        .onReceive(NotificationCenter.default.publisher(for: .cueSleepTimerFired)) { _ in
            guard let player, isPlaying else { return }
            SleepTimer.fadeOutAndPause(player) {
                player.volume = soundCheckVolume
                isPlaying = false
                userIntentionallyPaused = true
                updateNowPlayingInfo()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cueHandoffSeek)) { note in
            // Handoff for this mix while it's open here: jump to where the other device was.
            guard let item = video.catalogItem, let id = note.userInfo?["libraryID"] as? String,
                  let time = note.userInfo?["time"] as? TimeInterval, id == item.libraryID else { return }
            seekToTime(time)
        }
        .task { if let item = video.catalogItem { CueHandoff.shared.playerOpened(item.libraryID) } }
        // On the player itself (not the menu), so rotating or a playback retry can't close it mid-paste.
        .sheet(isPresented: $showTracklistImport) {
            TracklistImportSheet(identifier: video.catalogItem?.libraryID ?? assetIdentifier,
                                 title: video.catalogItem?.title ?? video.name, duration: duration)
        }
        .onDisappear {
            if let item = video.catalogItem { CueHandoff.shared.playerClosed(item.libraryID) }
            trackIDTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cueSoundCheckChanged)) { _ in
            // Switched on: measures this video now if it never was.
            guard let player else { return }
            let localURL = video.catalogItem.map { CatalogMediaTransfer.shared.localURL(for: $0) }
                ?? (player.currentItem?.asset as? AVURLAsset)?.url
            SoundCheck.apply(to: player, identifier: video.catalogItem?.libraryID ?? assetIdentifier, localURL: localURL)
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
                    if self.retrySeekPosition == nil { player.play() }
                    self.isPlaying = true
                }
            }
        }
    }
    
    private func dismissUsingSystemTransition() {
        guard !dismissalRequested else { return }
        cancelVideoPreparation()
        dismissalRequested = true
        isVisible = false
        // Cancel late preparation/retry callbacks, but retain the player and its
        // last frame until the native cover finishes and onDisappear tears down.
        catalogPreparationTask?.cancel()
        catalogPreparationTask = nil
        setupGeneration = UUID()
        setupTask?.cancel()
        setupTask = nil
        seekGeneration = UUID()
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        player?.currentItem?.cancelPendingSeeks()
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        retrySeekPosition = nil
        wasPlayingBeforeBackground = false
        userIntentionallyPaused = true
        isPlaying = false
        player?.pause()
        onDismiss()
    }

    // Include all the same helper methods from VideoPlayerDetailView
    private func retryCatalogPlayback() {
        let position = retrySeekPosition ?? currentTime
        let target = position.isFinite ? max(0, position) : 0
        let shouldPlay = isPlaying || (wasPlayingBeforeBackground && !userIntentionallyPaused
            && !userPausedFromLockScreen && !isInterrupted)
        stopPlayerImmediately()
        retrySeekPosition = target
        isPlaying = shouldPlay
        wasPlayingBeforeBackground = shouldPlay
        userIntentionallyPaused = !shouldPlay
        setupPlayer()
        observeCatalogRetryReadiness()
    }

    private func observeCatalogRetryReadiness() {
        updateNowPlayingInfo()
        guard seekError == nil, retrySeekPosition != nil, let replacement = player, let item = replacement.currentItem else { return }
        retryGeneration = UUID()
        let generation = retryGeneration
        seekWatchdog?.cancel()
        retryStatusObserver?.invalidate()
        seekWatchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            failVideoSeek(replacement, generation: generation, message: "Couldn’t prepare this mix. Try again.")
        }
        retryStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak replacement] item, _ in
            DispatchQueue.main.async {
                guard let replacement, self.player === replacement, replacement.currentItem === item,
                      self.retryGeneration == generation else { return }
                if item.status == .readyToPlay {
                    self.seekAfterCatalogRetry(replacement)
                } else if item.status == .failed {
                    self.failVideoSeek(replacement, generation: generation, message: "Couldn’t read this mix. Try again.")
                }
            }
        }
    }

    private func failVideoSeek(_ replacement: AVPlayer, generation: UUID, message: String) {
        guard player === replacement, retryGeneration == generation, retrySeekPosition != nil else { return }
        preparationWatchdog?.cancel()
        preparationWatchdog = nil
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        replacement.currentItem?.cancelPendingSeeks()
        replacement.pause()
        wasPlayingBeforeBackground = isPlaying
        isPlaying = false
        isSeeking = false
        isDragging = false
        seekError = message
        updateNowPlayingInfo()
    }

    private var canSaveVideoPosition: Bool {
        retrySeekPosition == nil && seekError == nil && !isSeeking && !isDragging &&
        player?.currentItem?.status == .readyToPlay && currentTime.isFinite && currentTime >= 0
    }

    private func saveVideoPlaybackState() {
        guard canSaveVideoPosition else { return }
        PlaybackStateManager.shared.saveVideoPlayback(assetIdentifier: assetIdentifier, position: currentTime, isPlaying: isPlaying)
    }


    private func seekAfterCatalogRetry(_ replacement: AVPlayer) {
        guard player === replacement, let requested = retrySeekPosition,
              let item = replacement.currentItem, item.status == .readyToPlay else { return }
        let length = item.duration.seconds
        if length.isFinite && length > 0 { duration = length }
        let target = length.isFinite && length > 0 ? min(requested, length) : requested
        retrySeekPosition = target
        retryGeneration = UUID()
        let generation = retryGeneration
        seekWatchdog?.cancel()
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        item.cancelPendingSeeks()
        replacement.pause()
        seekWatchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            failVideoSeek(replacement, generation: generation, message: "Couldn’t seek in this mix. Try again.")
        }
        item.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            DispatchQueue.main.async {
                guard self.player === replacement, replacement.currentItem === item,
                      self.retryGeneration == generation else { return }
                let actual = item.currentTime().seconds
                guard finished, item.status == .readyToPlay, actual.isFinite, actual >= 0 else {
                    self.failVideoSeek(replacement, generation: generation, message: "Couldn’t seek in this mix. Try again.")
                    return
                }
                self.preparationWatchdog?.cancel()
                self.preparationWatchdog = nil
                self.seekWatchdog?.cancel()
                self.seekWatchdog = nil
                self.seekError = nil
                self.retrySeekPosition = nil
                self.currentTime = actual
                self.isSeeking = false
                self.isDragging = false
                if self.isPlaying && !self.isInterrupted && !self.userPausedFromLockScreen { replacement.play() }
                self.saveVideoPlaybackState()
                self.bookmarkManager.savePlaybackProgress(videoIdentifier: self.assetIdentifier, timestamp: actual)
                self.updateNowPlayingInfo()
            }
        }
    }

    private func stopPlayerImmediately() {
        cancelVideoPreparation()
        if let item = video.catalogItem { CueHandoff.shared.stop(identifier: item.libraryID) }
        // Catalog videos may carry on as audio (the Library decides); other videos end here.
        if video.catalogItem == nil { HighlightsMode.shared.stop(identifier: assetIdentifier) }
        itemObservers.removeAll()
        catalogPreparationTask?.cancel()
        catalogPreparationTask = nil
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        player?.currentItem?.cancelPendingSeeks()
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        retrySeekPosition = nil
        seekError = nil
        print("Stopping player IMMEDIATELY - no delay")

        setupGeneration = UUID()
        setupTask?.cancel()
        setupTask = nil
        seekGeneration = UUID()
        isSeeking = false
        isDragging = false
        wasPlayingBeforeBackground = false
        userIntentionallyPaused = true

        // A disappearing tab must not release a player already owned by another tab.
        let ownedPlayer = self.player
        let ownedCurrentPlayer = ownedPlayer.map {
            VideoPlayerManager.shared.isCurrentPlayer($0)
        } ?? false

        self.rateObserver?.invalidate()
        self.rateObserver = nil
        
        if self.observerAdded, let observer = self.observer, let playerItem = self.playerItem {
            playerItem.removeObserver(observer, forKeyPath: "status")
            self.observer = nil
            self.observerAdded = false
        }
        
        if let timeObserver = self.timeObserver {
            ownedPlayer?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }

        if let player = ownedPlayer {
            player.pause()
            player.rate = 0.0
            player.replaceCurrentItem(with: nil)
            VideoPlayerManager.shared.stopCurrentPlayer(ifMatching: player)
        }

        self.player = nil
        self.playerItem = nil
        self.isPlaying = false
        
        self.keepAliveTimer?.invalidate()
        self.keepAliveTimer = nil
        self.thumbnailUpdateTimer?.invalidate()
        self.thumbnailUpdateTimer = nil
        
        // No background tasks to end - we don't use them anymore
        
        // A video closed while playing continues as audio in NowPlayingSession, which has
        // already installed its own lock-screen controls; don't wipe them.
        if ownedCurrentPlayer && NowPlayingSession.shared.file == nil {
            let commandCenter = MPRemoteCommandCenter.shared()
            commandCenter.playCommand.removeTarget(nil)
            commandCenter.pauseCommand.removeTarget(nil)
            commandCenter.togglePlayPauseCommand.removeTarget(nil)
            commandCenter.stopCommand.removeTarget(nil)
            commandCenter.skipForwardCommand.removeTarget(nil)
            commandCenter.skipBackwardCommand.removeTarget(nil)
            commandCenter.nextTrackCommand.removeTarget(nil)
            commandCenter.previousTrackCommand.removeTarget(nil)

            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }

        self.wasPlayingBeforeBackground = false
        self.userPausedFromLockScreen = false
        self.userIntentionallyPaused = true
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
                        if self.retrySeekPosition == nil { player?.play() }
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
                guard self.isVisible, self.player === player,
                      VideoPlayerManager.shared.isCurrentPlayer(player), self.retrySeekPosition == nil, self.seekError == nil, player.currentItem?.status == .readyToPlay else { return }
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
                        guard self.isVisible, self.player === player,
                              VideoPlayerManager.shared.isCurrentPlayer(player), self.retrySeekPosition == nil, self.seekError == nil, player.currentItem?.status == .readyToPlay else { return }
                        // Double check conditions haven't changed
                        if player.rate == 0 &&
                           !self.userPausedFromLockScreen &&
                           !self.userIntentionallyPaused {
                            print("▶️ Executing auto-resume")
                            if self.retrySeekPosition == nil { player.play() }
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
        commandCenter.togglePlayPauseCommand.removeTarget(nil)
        commandCenter.stopCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)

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

                if self.retrySeekPosition == nil { self.player?.play() }
                self.isPlaying = true
                if self.seekError != nil { self.retryCatalogPlayback() }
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

        commandCenter.togglePlayPauseCommand.addTarget { _ in
            DispatchQueue.main.async {
                print("⏯️ Lock screen toggle play/pause command received")
                if self.isPlaying {
                    self.userPausedFromLockScreen = true
                    self.userIntentionallyPaused = true
                    self.wasPlayingBeforeBackground = false
                    self.player?.pause()
                    self.isPlaying = false
                } else {
                    self.userPausedFromLockScreen = false
                    self.userIntentionallyPaused = false
                    self.wasPlayingBeforeBackground = true
                    self.isInterrupted = false
                    do {
                        try AVAudioSession.sharedInstance().setActive(true, options: [])
                    } catch {
                        print("Failed to activate audio session: \(error)")
                    }
                    if self.retrySeekPosition == nil { self.player?.play() }
                    self.isPlaying = true
                    if self.seekError != nil { self.retryCatalogPlayback() }
                }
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
            guard self.player != nil else { return .commandFailed }
            DispatchQueue.main.async {
                print("⏩ Lock screen: Skip forward 15 minutes")
                self.skipForward(minutes: 15)
                self.updateNowPlayingInfo()
            }
            return .success
        }

        commandCenter.skipBackwardCommand.addTarget { event in
            guard self.player != nil else { return .commandFailed }
            DispatchQueue.main.async {
                print("⏪ Lock screen: Skip backward 15 minutes")
                self.skipBackward(minutes: 15)
                self.updateNowPlayingInfo()
            }
            return .success
        }
        
        commandCenter.nextTrackCommand.addTarget { _ in
            guard self.player != nil else { return .commandFailed }
            DispatchQueue.main.async {
                // Moment to moment (the mix's tracks), else 5 minutes.
                if let target = BookmarkManager.shared.trackTarget(videoIdentifier: self.assetIdentifier, from: self.currentTime, forward: true) {
                    self.seekToTime(target)
                } else {
                    self.skipForward(minutes: 5)
                }
                self.updateNowPlayingInfo()
            }
            return .success
        }

        commandCenter.previousTrackCommand.addTarget { _ in
            guard self.player != nil else { return .commandFailed }
            DispatchQueue.main.async {
                if let target = BookmarkManager.shared.trackTarget(videoIdentifier: self.assetIdentifier, from: self.currentTime, forward: false) {
                    self.seekToTime(target)
                } else {
                    self.skipBackward(minutes: 5)
                }
                self.updateNowPlayingInfo()
            }
            return .success
        }
    }
    
    private func updateNowPlayingInfo() {
        guard let player = player, let playerItem = playerItem else { return }
        guard isVisible, VideoPlayerManager.shared.isCurrentPlayer(player) else { return }
        guard playerItem.status == .readyToPlay else { return }

        var nowPlayingInfo = NowPlayingMetadata.info(title: video.catalogItem?.title ?? video.name, artist: video.catalogItem?.artist)

        let duration = playerItem.duration
        if duration.isValid && !duration.isIndefinite {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration.seconds
        }

        let currentTime = player.currentTime()
        if let retrySeekPosition {
            nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = retrySeekPosition
        } else if currentTime.isValid {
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
        // Lock-screen art needn't be frame-exact; a tolerance avoids decoding from the previous
        // keyframe of long-GOP 4K files.
        let tolerance = CMTime(seconds: 2, preferredTimescale: 600)
        imageGenerator.requestedTimeToleranceAfter = tolerance
        imageGenerator.requestedTimeToleranceBefore = tolerance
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
            // Paused, the frame hasn't changed.
            guard (self.player?.rate ?? 0) > 0 else { return }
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
    
    private func cancelVideoPreparation() {
        preparationGeneration = UUID()
        setupGeneration = UUID()
        catalogPreparationTask?.cancel()
        catalogPreparationTask = nil
        setupTask?.cancel()
        setupTask = nil
        preparationWatchdog?.cancel()
        preparationWatchdog = nil
    }

    private func canCompleteVideoPreparation(_ generation: UUID, setup: UUID? = nil) -> Bool {
        isVisible && preparationGeneration == generation &&
        (setup == nil || setupGeneration == setup) && !Task.isCancelled
    }

    private func beginVideoPreparation() {
        cancelVideoPreparation()
        seekError = nil
        isLoadingVideo = true
        loadingError = nil
        if retrySeekPosition == nil {
            isPlaying = !userIntentionallyPaused && !userPausedFromLockScreen && !isInterrupted
            wasPlayingBeforeBackground = isPlaying
        }
        let generation = preparationGeneration
        preparationWatchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            failVideoPreparation(generation, message: "Couldn’t prepare this mix. Try again.")
        }
    }

    private func failVideoPreparation(_ generation: UUID, message: String) {
        guard canCompleteVideoPreparation(generation) else { return }
        let position = retrySeekPosition ?? currentTime
        retrySeekPosition = position.isFinite && position >= 0 ? position : 0
        let shouldPlay = isPlaying || (wasPlayingBeforeBackground && !userIntentionallyPaused
            && !userPausedFromLockScreen && !isInterrupted)
        cancelVideoPreparation()
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        player?.currentItem?.cancelPendingSeeks()
        player?.pause()
        wasPlayingBeforeBackground = shouldPlay
        isPlaying = false
        isSeeking = false
        isDragging = false
        seekError = message
        isLoadingVideo = false
        loadingError = message
        updateNowPlayingInfo()
    }

    private func finishVideoPreparation(_ generation: UUID) {
        guard canCompleteVideoPreparation(generation) else { return }
        guard player?.currentItem != nil else {
            failVideoPreparation(generation, message: "Couldn’t load this mix. Try again.")
            return
        }
        if let seekError {
            cancelVideoPreparation()
            isLoadingVideo = false
            loadingError = seekError
            return
        }
        if retrySeekPosition == nil {
            let position = currentTime
            retrySeekPosition = position.isFinite && position >= 0 ? position : 0
        }
        if seekWatchdog == nil { observeCatalogRetryReadiness() }
        VideoPlayerExpandedView.shouldAutoPlayNextVideo = false
    }

    private func restoreBackgroundVideoRequest() {
        guard retrySeekPosition == nil, let item = video.catalogItem,
              let request = NowPlayingSession.shared.consumeVideoReopen(item) else { return }
        retrySeekPosition = request.position
        currentTime = request.position
        wasPlayingBeforeBackground = request.playing
        userIntentionallyPaused = !request.playing
        isPlaying = request.error == nil && request.playing
        seekError = request.error
    }

    private func setupPlayer() {
        guard isVisible else { return }
        beginVideoPreparation()
        restoreBackgroundVideoRequest()
        let generation = preparationGeneration
        guard let item = video.catalogItem,
              CatalogMediaTransfer.shared.localURL(for: item) == nil else {
            setupPreparedPlayer()
            return
        }
        catalogPreparationTask = Task {
            _ = await CatalogLocalVideos.shared.check(item)
            guard canCompleteVideoPreparation(generation) else { return }
            catalogPreparationTask = nil
            setupPreparedPlayer()
            if retrySeekPosition != nil { observeCatalogRetryReadiness() }
        }
    }

    private func handlePlayerStatusChange(_ item: AVPlayerItem) {
        guard isVisible, playerItem === item, seekError == nil else { return }
        switch item.status {
        case .readyToPlay:
            isLoadingVideo = false
            loadingError = nil
            updateNowPlayingInfo()
        case .failed:
            isLoadingVideo = false
            loadingError = item.error?.localizedDescription ?? "This video could not load. Try again."
        case .unknown:
            isLoadingVideo = true
        @unknown default:
            isLoadingVideo = true
        }
    }

    private func setupPreparedPlayer() {
        guard isVisible else { return }
        let preparation = preparationGeneration
        isLoadingVideo = true
        loadingError = nil
        setupTask?.cancel()
        let generation = UUID()
        setupGeneration = generation
        if video.duration.isFinite && video.duration > 0 {
            duration = video.duration
        }

        if video.url.scheme == "placeholder", let assetIdentifier = video.assetIdentifier {
            isLoadingVideo = true
            loadingError = nil

            setupTask = Task {
                if let actualURL = await loadVideoURL(for: assetIdentifier) {
                    await MainActor.run {
                        guard self.canCompleteVideoPreparation(preparation, setup: generation) else { return }
                        self.setupTask = nil
                        let playerItem = AVPlayerItem(url: actualURL)
                        self.playerItem = playerItem
                        self.player = CuePlaybackPlayer(playerItem: playerItem)
                        if let player = self.player {
                            SoundCheck.apply(to: player, identifier: assetIdentifier, localURL: actualURL)
                        }

                        VideoPlayerManager.shared.setCurrentPlayer(self.player)

                        self.player?.automaticallyWaitsToMinimizeStalling = false
                        self.player?.allowsExternalPlayback = true

                        // CRITICAL: Ensure audio is NOT muted
                        self.player?.isMuted = false
                        self.player?.volume = soundCheckVolume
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
                        if !isExperiment && self.duration >= 900 {
                            Task {
                                await VideoThumbnailCache.shared.preloadThumbnails(
                                    for: video.imageSource,
                                    duration: self.duration
                                )
                            }
                        }

                        itemObservers.removeAll()
                        itemObservers.add(NotificationCenter.default.addObserver(
                            forName: .AVPlayerItemNewErrorLogEntry,
                            object: playerItem,
                            queue: .main
                        ) { _ in
                            guard self.isVisible, self.playerItem === playerItem, self.player?.currentItem === playerItem else { return }
                            self.updateNowPlayingInfo()
                        })

                        itemObservers.add(NotificationCenter.default.addObserver(
                            forName: .AVPlayerItemDidPlayToEndTime,
                            object: playerItem,
                            queue: .main
                        ) { _ in
                            guard self.isVisible, self.playerItem === playerItem, self.player?.currentItem === playerItem else { return }
                            if SleepTimer.shared.consumeEndOfMix() {
                                self.player?.pause()
                                self.isPlaying = false
                                return
                            }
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
                        })

                        let playerObserver = PlayerObserver()
                        playerObserver.onStatusChange = {
                            Task { @MainActor in self.handlePlayerStatusChange(playerItem) }
                        }
                        self.observer = playerObserver
                        playerItem.addObserver(playerObserver, forKeyPath: "status", options: [.new], context: nil)
                        self.observerAdded = true

                        self.updateNowPlayingInfo()
                        self.observePlayerRate()
                        self.setupTimeObserver()
                        self.startThumbnailUpdateTimer()

                        let durationSeconds = playerItem.duration.seconds
                        if durationSeconds.isFinite && durationSeconds > 0 {
                            self.duration = durationSeconds
                        }

                        self.handlePlayerStatusChange(playerItem)

                        // Check if we should restore to a specific position
                        // A Photos copy of a catalog mix (aliased by CatalogLocalVideos) also has a
                        // per-mix position that may have come from the Mac; the newer one wins.
                        let isCatalogCopy = MomentsMediaIdentity.canonicalIdentifier(assetIdentifier).hasPrefix("catalog:")
                        let syncedDate = isCatalogCopy ? BookmarkManager.shared.playbackProgressDate(videoIdentifier: assetIdentifier) : nil
                        if self.retrySeekPosition == nil, let state = PlaybackStateManager.shared.getLastPlaybackState(includingPaused: isExperiment),
                           state.source == .video,
                           state.identifier == assetIdentifier,
                           (syncedDate ?? .distantPast) <= state.timestamp {
                            print("🎯 Seeking to restored position: \(state.position)s")
                            self.isPlaying = state.wasPlaying && !self.userIntentionallyPaused && !self.userPausedFromLockScreen && !self.isInterrupted
                            self.wasPlayingBeforeBackground = self.isPlaying
                            self.userIntentionallyPaused = !self.isPlaying
                            self.seekToTime(state.position)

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
                            self.player?.volume = soundCheckVolume
                            print("🔊 Starting playback - isMuted=\(self.player?.isMuted ?? true), volume=\(self.player?.volume ?? 0)")
                        } else {
                            let synced = BookmarkManager.shared.getPlaybackProgress(videoIdentifier: assetIdentifier)
                            if isCatalogCopy, self.retrySeekPosition == nil, synced > 5,
                               !(durationSeconds.isFinite && durationSeconds > 0 && synced > durationSeconds - 10) {
                                self.isPlaying = !self.userIntentionallyPaused && !self.userPausedFromLockScreen && !self.isInterrupted
                                self.wasPlayingBeforeBackground = self.isPlaying
                                self.seekToTime(synced)
                            }
                            // Auto-play if we should (either first video or next video after previous ended)
                            // Always play on first load, or if shouldAutoPlayNextVideo is set (from previous video ending)
                            let shouldAutoPlay = VideoPlayerExpandedView.shouldAutoPlayNextVideo || !self.wasPlayingBeforeBackground
                            if shouldAutoPlay && self.retrySeekPosition == nil && !self.userIntentionallyPaused && !self.userPausedFromLockScreen && !self.isInterrupted {
                                // Ensure audio session is active before starting playback
                                do {
                                    try AVAudioSession.sharedInstance().setActive(true)
                                } catch {
                                    print("Failed to activate audio session before auto-play: \(error)")
                                }
                                self.isPlaying = true
                                self.wasPlayingBeforeBackground = true
                                // Reset static flag after using it
                                VideoPlayerExpandedView.shouldAutoPlayNextVideo = false
                            }
                        }
                        self.finishVideoPreparation(preparation)
                    }
                } else {
                    await MainActor.run {
                        guard self.canCompleteVideoPreparation(preparation, setup: generation) else { return }
                        self.failVideoPreparation(preparation, message: "This video may be in iCloud or unavailable. Try again.")
                    }
                }
            }
        } else {
            let url = video.url
            let playerItem = video.catalogItem.map { CatalogMediaTransfer.shared.playerItem(for: $0) } ?? AVPlayerItem(url: url)
            self.playerItem = playerItem
            player = CuePlaybackPlayer(playerItem: playerItem)
            if let player, let item = video.catalogItem {
                SoundCheck.apply(to: player, identifier: item.libraryID, localURL: CatalogMediaTransfer.shared.localURL(for: item))
            }
            
            VideoPlayerManager.shared.setCurrentPlayer(player)
            if retrySeekPosition == nil, video.catalogItem != nil {
                // Resume from whichever is newer: this device's last-playback slot, or the per-mix
                // position (which moments sync may have brought over from the Mac).
                let slot = PlaybackStateManager.shared.getLastPlaybackState(includingPaused: isExperiment)
                    .flatMap { $0.source == .video && $0.identifier == video.id ? $0 : nil }
                let synced = BookmarkManager.shared.getPlaybackProgress(videoIdentifier: video.id)
                let syncedDate = BookmarkManager.shared.playbackProgressDate(videoIdentifier: video.id)
                if let restore = VideoPlaybackRestoration.target(slot: slot, synced: synced,
                                                                  syncedDate: syncedDate, duration: video.duration) {
                    isPlaying = restore.playing && !userIntentionallyPaused && !userPausedFromLockScreen && !isInterrupted
                    wasPlayingBeforeBackground = isPlaying
                    userIntentionallyPaused = !isPlaying
                    seekToTime(restore.position)
                }
            }
            
            player?.automaticallyWaitsToMinimizeStalling = false
            player?.allowsExternalPlayback = true

            // CRITICAL: Ensure audio is NOT muted
            player?.isMuted = false
            player?.volume = soundCheckVolume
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
            if !isExperiment && self.duration >= 900 {
                Task {
                    await VideoThumbnailCache.shared.preloadThumbnails(
                        for: video.imageSource,
                        duration: self.duration
                    )
                }
            }
            
            itemObservers.removeAll()
            itemObservers.add(NotificationCenter.default.addObserver(
                forName: .AVPlayerItemNewErrorLogEntry,
                object: playerItem,
                queue: .main
            ) { _ in
                guard self.isVisible, self.playerItem === playerItem, self.player?.currentItem === playerItem else { return }
                self.updateNowPlayingInfo()
            })
            
            itemObservers.add(NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: playerItem,
                queue: .main
            ) { _ in
                guard self.isVisible, self.playerItem === playerItem, self.player?.currentItem === playerItem else { return }
                if SleepTimer.shared.consumeEndOfMix() {
                    self.player?.pause()
                    self.isPlaying = false
                    return
                }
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
            })
            
            let playerObserver = PlayerObserver()
            playerObserver.onStatusChange = {
                Task { @MainActor in self.handlePlayerStatusChange(playerItem) }
            }
            self.observer = playerObserver
            playerItem.addObserver(playerObserver, forKeyPath: "status", options: [.new], context: nil)
            self.observerAdded = true
            
            updateNowPlayingInfo()
            observePlayerRate()
            setupTimeObserver()
            startThumbnailUpdateTimer()
            
            let durationSeconds = playerItem.duration.seconds
            if durationSeconds.isFinite && durationSeconds > 0 {
                self.duration = durationSeconds
            }

            handlePlayerStatusChange(playerItem)
            
            // Auto-play if we should (either first video or next video after previous ended)
            // Always play on first load, or if shouldAutoPlayNextVideo is set (from previous video ending)
            let shouldAutoPlay = VideoPlayerExpandedView.shouldAutoPlayNextVideo || !wasPlayingBeforeBackground
            if shouldAutoPlay && self.retrySeekPosition == nil && !self.userIntentionallyPaused && !self.userPausedFromLockScreen && !self.isInterrupted {
                // Ensure audio session is active before starting playback
                do {
                    try AVAudioSession.sharedInstance().setActive(true)
                } catch {
                    print("Failed to activate audio session before auto-play: \(error)")
                }
                // Ensure audio is unmuted before playing
                player?.isMuted = false
                player?.volume = soundCheckVolume
                print("🔊 Starting playback - isMuted=\(player?.isMuted ?? true), volume=\(player?.volume ?? 0)")
                isPlaying = true
                wasPlayingBeforeBackground = true
                // Reset static flag after using it
                VideoPlayerExpandedView.shouldAutoPlayNextVideo = false
            }
            finishVideoPreparation(preparation)
        }
    }
    
    /// Lets NowPlayingSession continue a closed catalog video as audio from this second.
    private func reportVideoPosition(_ position: Double) {
        ListeningLog.shared.observe(mix: video.assetIdentifier ?? video.id, title: video.catalogItem?.title ?? video.name,
                                    position: position, playing: isPlaying)
        // Photos videos have moments too: highlights and the end-of-track timer work for every video.
        let identifier = video.catalogItem?.libraryID ?? assetIdentifier
        if !isSeeking, !dismissalRequested, let jump = HighlightsMode.shared.jumpTarget(identifier: identifier, time: position) {
            SleepTimer.shared.noteJump(identifier: identifier, to: jump)
            seekToTime(jump)
        }
        if isPlaying, !dismissalRequested { SleepTimer.shared.checkTrackEnd(identifier: identifier, time: position) }
        guard let item = video.catalogItem, !dismissalRequested else { return }
        NowPlayingSession.shared.noteVideo(item, time: position, playing: isPlaying)
        CueHandoff.shared.update(identifier: item.libraryID, title: item.title, position: position)
    }

    private func setupTimeObserver() {
        guard let player = player else { return }
        if retrySeekPosition != nil { observeCatalogRetryReadiness() }
        
        // Each tick re-renders the whole player; 4 Hz with the scrubber's 0.2 s easing looks the
        // same as 10 Hz on long mixes (one point of scrubber ≈ tens of seconds).
        let interval = CMTime(seconds: 0.25, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            guard self.isVisible, self.player === player,
                  VideoPlayerManager.shared.isCurrentPlayer(player),
                  self.retrySeekPosition == nil, self.seekError == nil, player.currentItem?.status == .readyToPlay else { return }
            guard !self.isDragging && !self.isSeeking else { return }
            let position = player.currentTime().seconds
            guard position.isFinite, position >= 0 else { return }
            self.currentTime = position

            if let playerItem = self.playerItem,
               playerItem.duration.isValid && !playerItem.duration.isIndefinite,
               playerItem.duration.seconds.isFinite && playerItem.duration.seconds > 0 {
                self.duration = playerItem.duration.seconds
            }

            self.isPlaying = player.rate > 0
            // Closing a playing catalog video continues its audio in the mini player; the
            // dismissal's own pause must not read as the listener pausing.
            self.reportVideoPosition(position)

            // Only the settled item clock may replace the restoration slot.
            self.saveVideoPlaybackState()
        }
    }
    
    private func togglePlayPause() {
        SleepTimer.shared.interruptFade()
        guard let player = player else {
            isPlaying.toggle()
            wasPlayingBeforeBackground = isPlaying
            userIntentionallyPaused = !isPlaying
            if isPlaying, seekError != nil { retryCatalogPlayback() }
            return
        }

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
            player.volume = soundCheckVolume
            if self.retrySeekPosition == nil { player.play() }
            isPlaying = true
            wasPlayingBeforeBackground = true
            userIntentionallyPaused = false // User explicitly played
        }
        if isPlaying, seekError != nil { retryCatalogPlayback(); return }
        saveVideoPlaybackState()
        updateNowPlayingInfo()
    }
    
    private func seekToTime(_ time: Double) {
        guard time.isFinite, abs(time) < Double(Int64.max) / 600,
              let player, let item = player.currentItem else { return }
        if seekError != nil {
            isPlaying = wasPlayingBeforeBackground && !userIntentionallyPaused && !userPausedFromLockScreen && !isInterrupted
        }
        let target = max(0, time)
        retrySeekPosition = target
        seekError = nil
        isSeeking = true
        currentTime = target
        player.pause()
        if item.status == .readyToPlay { seekAfterCatalogRetry(player) }
        else { observeCatalogRetryReadiness() }
        updateNowPlayingInfo()
    }

    private func skipBackward(minutes: Int) {
        if let target = retrySeekPosition {
            seekToTime(target - Double(minutes * 60))
            return
        }
        guard let player else { return }
        let position = player.currentTime().seconds
        guard position.isFinite else { return }
        let target = max(0, position - Double(minutes * 60))
        seekToTime(round(target / 900) * 900)
    }

    private func skipForward(minutes: Int) {
        if let target = retrySeekPosition {
            seekToTime(target + Double(minutes * 60))
            return
        }
        guard let player else { return }
        let position = player.currentTime().seconds
        guard position.isFinite else { return }
        let amount = Double(minutes * 60)
        let requested = position + amount
        let target = minutes == 15 || minutes == 30 ? round(requested / 900) * 900 : requested
        let length = player.currentItem?.duration.seconds ?? .nan
        if length.isFinite && length > 0 && (length - position <= amount || target >= length) {
            let currentVideo = video
            self.player?.pause()
            stopPlayerImmediately()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.onDismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.onVideoEnd(currentVideo) }
            }
            return
        }
        seekToTime(target)
    }
    
    private func loadVideoURL(for identifier: String) async -> URL? {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = result.firstObject else { return nil }
        return await PhotosVideoURLRequest.load(asset, networkAllowed: true, timeout: 10)
    }

    // MARK: - Bookmark Functions

    private func updateBookmarkState() {
        isBookmarked = !bookmarksInCurrentSegment().isEmpty
    }

    private func toggleBookmark() {
        let segmentBookmarks = bookmarksInCurrentSegment()

        if segmentBookmarks.isEmpty {
            bookmarkManager.addBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime)
        } else {
            segmentBookmarks.forEach(bookmarkManager.removeBookmark)
        }

        updateBookmarkState()
    }

    private func bookmarksInCurrentSegment() -> [VideoBookmark] {
        let currentSegmentIndex = bookmarkSegmentIndex(for: currentTime)
        return bookmarkManager.bookmarks(for: assetIdentifier).filter {
            bookmarkSegmentIndex(for: $0.timestamp) == currentSegmentIndex
        }
    }

    private func bookmarkSegmentIndex(for timestamp: TimeInterval) -> Int {
        Int(normalizedBookmarkTime(timestamp) / bookmarkSegmentDuration)
    }

    private func normalizedBookmarkTime(_ timestamp: TimeInterval) -> TimeInterval {
        let effectiveDuration = max(duration > 0 ? duration : video.duration, 0)
        guard effectiveDuration > 0 else {
            return max(timestamp, 0)
        }

        return min(max(timestamp, 0), max(effectiveDuration - 0.001, 0))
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
    @State private var isVisible = false
    @State private var setupTask: Task<Void, Never>?
    @State private var setupGeneration = UUID()
    @State private var itemObservers = NotificationObserverBag()
    @State private var player: AVPlayer?
    @State private var catalogPreparationTask: Task<Void, Never>?
    @State private var preparationGeneration = UUID()
    @State private var preparationWatchdog: Task<Void, Never>?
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
    @State private var retryStatusObserver: NSKeyValueObservation?
    @State private var retrySeekPosition: Double?
    @State private var retryGeneration = UUID()
    @State private var seekWatchdog: Task<Void, Never>?
    @State private var seekError: String?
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

    /// Sound Check volume for this video (catalog mixes are measured under their catalog ID).
    private var soundCheckVolume: Float {
        SoundCheck.volume(for: video.catalogItem?.libraryID ?? assetIdentifier)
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
                if let bgPlayer = player {
                    BlurredBackgroundVideoView(player: bgPlayer)
                        .ignoresSafeArea()
                }

                VStack(spacing: 0) {
                    ZStack {
                        if let videoPlayer = player {
                            CustomVideoPlayerView(player: videoPlayer)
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
                        isVisible = false
                        stopPlayerImmediately()
                        dismiss()
                    }
                }
        )
            .onReceive(CatalogMediaTransfer.shared.$states) { states in
                guard isVisible else { return }
                if let item = video.catalogItem, states[item.id]?.phase == .saving,
                   player?.currentItem?.status == .failed {
                    retryCatalogPlayback()
                }
            }
            .onAppear {
                isVisible = true
                setupPlayer()
                
                // Initialize bookmark state
                updateBookmarkState()
            }
            .onChange(of: currentTime) { _, _ in
                // Update bookmark state when time changes
                updateBookmarkState()
            }
            .overlay(alignment: .top) {
            if let seekError {
                HStack(spacing: 12) {
                    Text(seekError).font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 4)
                    Button("Retry") { retryCatalogPlayback() }
                        .font(.system(size: 14, weight: .semibold))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .padding(.horizontal, 12)
                .foregroundColor(.white)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                .padding(.top, 64)
            }
        }
        .onChange(of: isPlaying) { _, _ in saveVideoPlaybackState() }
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
                        if self.retrySeekPosition == nil { player.play() }
                        self.isPlaying = true
                    }
                }
            }
        }
    
    private func retryCatalogPlayback() {
        let position = retrySeekPosition ?? currentTime
        let target = position.isFinite ? max(0, position) : 0
        let shouldPlay = isPlaying || (wasPlayingBeforeBackground && !userIntentionallyPaused
            && !userPausedFromLockScreen && !isInterrupted)
        stopPlayerImmediately()
        retrySeekPosition = target
        isPlaying = shouldPlay
        wasPlayingBeforeBackground = shouldPlay
        userIntentionallyPaused = !shouldPlay
        setupPlayer()
        observeCatalogRetryReadiness()
    }

    private func observeCatalogRetryReadiness() {
        updateNowPlayingInfo()
        guard seekError == nil, retrySeekPosition != nil, let replacement = player, let item = replacement.currentItem else { return }
        retryGeneration = UUID()
        let generation = retryGeneration
        seekWatchdog?.cancel()
        retryStatusObserver?.invalidate()
        seekWatchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            failVideoSeek(replacement, generation: generation, message: "Couldn’t prepare this mix. Try again.")
        }
        retryStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak replacement] item, _ in
            DispatchQueue.main.async {
                guard let replacement, self.player === replacement, replacement.currentItem === item,
                      self.retryGeneration == generation else { return }
                if item.status == .readyToPlay {
                    self.seekAfterCatalogRetry(replacement)
                } else if item.status == .failed {
                    self.failVideoSeek(replacement, generation: generation, message: "Couldn’t read this mix. Try again.")
                }
            }
        }
    }

    private func failVideoSeek(_ replacement: AVPlayer, generation: UUID, message: String) {
        guard player === replacement, retryGeneration == generation, retrySeekPosition != nil else { return }
        preparationWatchdog?.cancel()
        preparationWatchdog = nil
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        replacement.currentItem?.cancelPendingSeeks()
        replacement.pause()
        wasPlayingBeforeBackground = isPlaying
        isPlaying = false
        isSeeking = false
        isDragging = false
        seekError = message
        updateNowPlayingInfo()
    }

    private var canSaveVideoPosition: Bool {
        retrySeekPosition == nil && seekError == nil && !isSeeking && !isDragging &&
        player?.currentItem?.status == .readyToPlay && currentTime.isFinite && currentTime >= 0
    }

    private func saveVideoPlaybackState() {
        guard canSaveVideoPosition else { return }
        PlaybackStateManager.shared.saveVideoPlayback(assetIdentifier: assetIdentifier, position: currentTime, isPlaying: isPlaying)
    }


    private func seekAfterCatalogRetry(_ replacement: AVPlayer) {
        guard player === replacement, let requested = retrySeekPosition,
              let item = replacement.currentItem, item.status == .readyToPlay else { return }
        let length = item.duration.seconds
        if length.isFinite && length > 0 { duration = length }
        let target = length.isFinite && length > 0 ? min(requested, length) : requested
        retrySeekPosition = target
        retryGeneration = UUID()
        let generation = retryGeneration
        seekWatchdog?.cancel()
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        item.cancelPendingSeeks()
        replacement.pause()
        seekWatchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            failVideoSeek(replacement, generation: generation, message: "Couldn’t seek in this mix. Try again.")
        }
        item.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            DispatchQueue.main.async {
                guard self.player === replacement, replacement.currentItem === item,
                      self.retryGeneration == generation else { return }
                let actual = item.currentTime().seconds
                guard finished, item.status == .readyToPlay, actual.isFinite, actual >= 0 else {
                    self.failVideoSeek(replacement, generation: generation, message: "Couldn’t seek in this mix. Try again.")
                    return
                }
                self.preparationWatchdog?.cancel()
                self.preparationWatchdog = nil
                self.seekWatchdog?.cancel()
                self.seekWatchdog = nil
                self.seekError = nil
                self.retrySeekPosition = nil
                self.currentTime = actual
                self.isSeeking = false
                self.isDragging = false
                if self.isPlaying && !self.isInterrupted && !self.userPausedFromLockScreen { replacement.play() }
                self.saveVideoPlaybackState()
                self.bookmarkManager.savePlaybackProgress(videoIdentifier: self.assetIdentifier, timestamp: actual)
                self.updateNowPlayingInfo()
            }
        }
    }

    private func stopPlayerImmediately() {
        cancelVideoPreparation()
        itemObservers.removeAll()
        let ownedCurrentPlayer = player.map { VideoPlayerManager.shared.isCurrentPlayer($0) } ?? false
        catalogPreparationTask?.cancel()
        catalogPreparationTask = nil
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        player?.currentItem?.cancelPendingSeeks()
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        retrySeekPosition = nil
        seekError = nil
        isSeeking = false
        isDragging = false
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
        if let player { VideoPlayerManager.shared.stopCurrentPlayer(ifMatching: player) }
        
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
        if ownedCurrentPlayer && NowPlayingSession.shared.file == nil {
            let commandCenter = MPRemoteCommandCenter.shared()
            commandCenter.playCommand.removeTarget(nil)
            commandCenter.pauseCommand.removeTarget(nil)
            commandCenter.togglePlayPauseCommand.removeTarget(nil)
            commandCenter.stopCommand.removeTarget(nil)
            commandCenter.skipForwardCommand.removeTarget(nil)
            commandCenter.skipBackwardCommand.removeTarget(nil)
            commandCenter.nextTrackCommand.removeTarget(nil)
            commandCenter.previousTrackCommand.removeTarget(nil)

            // Clear now playing info IMMEDIATELY
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil

        }

        // Reset state and reject callbacks from the dismissed/replaced player.
        self.player = nil
        self.playerItem = nil
        self.isPlaying = false
        self.wasPlayingBeforeBackground = false
        self.userPausedFromLockScreen = false
    }
    

    
    private func observePlayerRate() {
        guard let player = player else { return }
        
        // Observe player rate to update playing state
        rateObserver = player.observe(\.rate, options: [.new, .initial]) { player, _ in
            DispatchQueue.main.async {
                guard self.player === player, self.retrySeekPosition == nil, self.seekError == nil, player.currentItem?.status == .readyToPlay else { return }
                self.isPlaying = player.rate > 0
                self.updateNowPlayingInfo()
                
                // Auto-resume if needed (without calling setActive)
                if player.rate == 0 && self.wasPlayingBeforeBackground && !self.userPausedFromLockScreen && !self.isInterrupted {
                    if self.retrySeekPosition == nil { player.play() }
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
                if self.retrySeekPosition == nil { player.play() }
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
                self.userIntentionallyPaused = false
                self.wasPlayingBeforeBackground = true
                self.isInterrupted = false

                // Ensure audio session is active
                do {
                    try AVAudioSession.sharedInstance().setActive(true, options: [])
                } catch {
                    print("Failed to activate audio session for play: \(error)")
                }

                if self.retrySeekPosition == nil { self.player?.play() }
                self.isPlaying = true
                if self.seekError != nil { self.retryCatalogPlayback() }
                self.updateNowPlayingInfo()
            }
            return .success
        }

        commandCenter.pauseCommand.addTarget { _ in

            DispatchQueue.main.async {
                print("Lock screen pause command received (DetailView)")
                // User manually paused from lock screen
                self.userPausedFromLockScreen = true
                self.userIntentionallyPaused = true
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
                self.userIntentionallyPaused = true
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
        guard isVisible, VideoPlayerManager.shared.isCurrentPlayer(player), player.currentItem === playerItem else { return }
        
        // Only update if player item is ready
        guard playerItem.status == .readyToPlay else { return }
        
        var nowPlayingInfo = [String: Any]()
        
        // Set app name as title
        nowPlayingInfo[MPMediaItemPropertyTitle] = NowPlayingMetadata.appTitle
        
        let duration = playerItem.duration
        if duration.isValid && !duration.isIndefinite {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration.seconds
        }
        
        let currentTime = player.currentTime()
        if let retrySeekPosition {
            nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = retrySeekPosition
        } else if currentTime.isValid {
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
    
    private func cancelVideoPreparation() {
        preparationGeneration = UUID()
        setupGeneration = UUID()
        catalogPreparationTask?.cancel()
        catalogPreparationTask = nil
        setupTask?.cancel()
        setupTask = nil
        preparationWatchdog?.cancel()
        preparationWatchdog = nil
    }

    private func canCompleteVideoPreparation(_ generation: UUID, setup: UUID? = nil) -> Bool {
        isVisible && preparationGeneration == generation &&
        (setup == nil || setupGeneration == setup) && !Task.isCancelled
    }

    private func beginVideoPreparation() {
        cancelVideoPreparation()
        seekError = nil

        if retrySeekPosition == nil {
            isPlaying = !userIntentionallyPaused && !userPausedFromLockScreen && !isInterrupted
            wasPlayingBeforeBackground = isPlaying
        }
        let generation = preparationGeneration
        preparationWatchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            failVideoPreparation(generation, message: "Couldn’t prepare this mix. Try again.")
        }
    }

    private func failVideoPreparation(_ generation: UUID, message: String) {
        guard canCompleteVideoPreparation(generation) else { return }
        let position = retrySeekPosition ?? currentTime
        retrySeekPosition = position.isFinite && position >= 0 ? position : 0
        let shouldPlay = isPlaying || (wasPlayingBeforeBackground && !userIntentionallyPaused
            && !userPausedFromLockScreen && !isInterrupted)
        cancelVideoPreparation()
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        player?.currentItem?.cancelPendingSeeks()
        player?.pause()
        wasPlayingBeforeBackground = shouldPlay
        isPlaying = false
        isSeeking = false
        isDragging = false
        seekError = message

        updateNowPlayingInfo()
    }

    private func finishVideoPreparation(_ generation: UUID) {
        guard canCompleteVideoPreparation(generation) else { return }
        guard player?.currentItem != nil else {
            failVideoPreparation(generation, message: "Couldn’t load this mix. Try again.")
            return
        }
        if seekError != nil {
            cancelVideoPreparation()
            return
        }
        if retrySeekPosition == nil {
            let position = currentTime
            retrySeekPosition = position.isFinite && position >= 0 ? position : 0
        }
        if seekWatchdog == nil { observeCatalogRetryReadiness() }

    }

    private func restoreBackgroundVideoRequest() {
        guard retrySeekPosition == nil, let item = video.catalogItem,
              let request = NowPlayingSession.shared.consumeVideoReopen(item) else { return }
        retrySeekPosition = request.position
        currentTime = request.position
        wasPlayingBeforeBackground = request.playing
        userIntentionallyPaused = !request.playing
        isPlaying = request.error == nil && request.playing
        seekError = request.error
    }

    private func setupPlayer() {
        guard isVisible else { return }
        beginVideoPreparation()
        restoreBackgroundVideoRequest()
        let generation = preparationGeneration
        guard let item = video.catalogItem,
              CatalogMediaTransfer.shared.localURL(for: item) == nil else {
            setupPreparedPlayer()
            return
        }
        catalogPreparationTask = Task {
            _ = await CatalogLocalVideos.shared.check(item)
            guard canCompleteVideoPreparation(generation) else { return }
            catalogPreparationTask = nil
            setupPreparedPlayer()
            if retrySeekPosition != nil { observeCatalogRetryReadiness() }
        }
    }

    private func setupPreparedPlayer() {
        guard isVisible else { return }
        let preparation = preparationGeneration
        setupTask?.cancel()
        setupGeneration = UUID()
        let generation = setupGeneration
        if video.duration.isFinite && video.duration > 0 { duration = video.duration }
        // Check if we need to load the actual video URL (lazy loading)
        if video.url.scheme == "placeholder", let assetIdentifier = video.assetIdentifier {
            // Load the actual video URL
            setupTask = Task {
                if let actualURL = await loadVideoURL(for: assetIdentifier) {
                    await MainActor.run {
                        guard self.canCompleteVideoPreparation(preparation, setup: generation) else { return }
                        self.setupTask = nil
                        let playerItem = AVPlayerItem(url: actualURL)
                        self.playerItem = playerItem
                        self.player = CuePlaybackPlayer(playerItem: playerItem)
                        if let player = self.player {
                            SoundCheck.apply(to: player, identifier: assetIdentifier, localURL: actualURL)
                        }
                        
                        // Register with shared manager to ensure only one video plays at a time
                        VideoPlayerManager.shared.setCurrentPlayer(self.player)
                        
                        // Configure player for background playback
                        self.player?.automaticallyWaitsToMinimizeStalling = false
                        self.player?.allowsExternalPlayback = true // Allow AirPlay
                        
                        // Ensure audio plays even when silent switch is on
                        self.player?.isMuted = false
                        self.player?.volume = soundCheckVolume
                        
                        // Prevent player from pausing when app goes to background
                        self.player?.preventsDisplaySleepDuringVideoPlayback = true

                        // Enable background playback (iOS 16+)
                        if #available(iOS 16.0, *) {
                            self.player?.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
                        }

                        // Set up remote command center
                        self.setupRemoteCommandCenter()

                        // Time observer is set up in setupTimeObserver()

                        // Update now playing info when item is ready
                        itemObservers.add(NotificationCenter.default.addObserver(
                            forName: .AVPlayerItemNewErrorLogEntry,
                            object: playerItem,
                            queue: .main
                        ) { _ in
                            guard self.isVisible, self.playerItem === playerItem, self.player?.currentItem === playerItem else { return }
                            self.updateNowPlayingInfo()
                        })

                        // Observe when video ends to dismiss player
                        itemObservers.add(NotificationCenter.default.addObserver(
                            forName: .AVPlayerItemDidPlayToEndTime,
                            object: playerItem,
                            queue: .main
                        ) { _ in
                            guard self.isVisible, self.playerItem === playerItem, self.player?.currentItem === playerItem else { return }
                            print("Video ended, dismissing player")
                            self.player?.pause()
                            self.stopPlayerImmediately()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                                self.dismiss()
                            }
                        })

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
                        if durationSeconds.isFinite && durationSeconds > 0 {
                            self.duration = durationSeconds
                        }

                        self.finishVideoPreparation(preparation)
                    }
                } else {
                    await MainActor.run {
                        guard self.canCompleteVideoPreparation(preparation, setup: generation) else { return }
                        self.failVideoPreparation(preparation, message: "This video may be in iCloud or unavailable. Try again.")
                    }
                }
            }
        } else {
            // Use the URL directly
            let url = video.url
            let playerItem = video.catalogItem.map { CatalogMediaTransfer.shared.playerItem(for: $0) } ?? AVPlayerItem(url: url)
            self.playerItem = playerItem
            player = CuePlaybackPlayer(playerItem: playerItem)
            if let player, let item = video.catalogItem {
                SoundCheck.apply(to: player, identifier: item.libraryID, localURL: CatalogMediaTransfer.shared.localURL(for: item))
            }
            
            // Register with shared manager to ensure only one video plays at a time
            VideoPlayerManager.shared.setCurrentPlayer(player)
            
            // Configure player for background playback
            player?.automaticallyWaitsToMinimizeStalling = false
            player?.allowsExternalPlayback = true // Allow AirPlay
            
            // Ensure audio plays even when silent switch is on
            player?.isMuted = false
            player?.volume = soundCheckVolume
            
            // Prevent player from pausing when app goes to background
            player?.preventsDisplaySleepDuringVideoPlayback = true

            // Enable background playback (iOS 16+)
            if #available(iOS 16.0, *) {
                player?.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
            }

            // Set up remote command center
            setupRemoteCommandCenter()

            // Time observer is set up in setupTimeObserver()

            // Update now playing info when item is ready
            itemObservers.add(NotificationCenter.default.addObserver(
                forName: .AVPlayerItemNewErrorLogEntry,
                object: playerItem,
                queue: .main
            ) { _ in
                guard self.isVisible, self.playerItem === playerItem, self.player?.currentItem === playerItem else { return }
                self.updateNowPlayingInfo()
            })

            // Observe when video ends to dismiss player
            itemObservers.add(NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: playerItem,
                queue: .main
            ) { _ in
                guard self.isVisible, self.playerItem === playerItem, self.player?.currentItem === playerItem else { return }
                print("Video ended, dismissing player")
                self.player?.pause()
                self.stopPlayerImmediately()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.dismiss()
                }
            })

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
            if durationSeconds.isFinite && durationSeconds > 0 {
                self.duration = durationSeconds
            }
            
            finishVideoPreparation(preparation)
        }
    }
    
    private func setupTimeObserver() {
        guard let player = player else { return }
        if retrySeekPosition != nil { observeCatalogRetryReadiness() }
        
        let interval = CMTime(seconds: 0.1, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            // Don't update if dragging or seeking
            guard self.player === player, self.retrySeekPosition == nil, self.seekError == nil,
                  player.currentItem?.status == .readyToPlay, !self.isDragging && !self.isSeeking else { return }
            let position = player.currentTime().seconds
            guard position.isFinite, position >= 0 else { return }
            self.currentTime = position
            
            // Update duration if needed
            if let playerItem = self.playerItem, playerItem.duration.isValid && !playerItem.duration.isIndefinite {
                self.duration = playerItem.duration.seconds
            }
            
            // Update playing state
            self.isPlaying = player.rate > 0
        }
    }
    
    private func togglePlayPause() {
        guard let player = player else {
            isPlaying.toggle()
            wasPlayingBeforeBackground = isPlaying
            userIntentionallyPaused = !isPlaying
            if isPlaying, seekError != nil { retryCatalogPlayback() }
            return
        }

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
            player.volume = soundCheckVolume
            if self.retrySeekPosition == nil { player.play() }
            isPlaying = true
            wasPlayingBeforeBackground = true
            userIntentionallyPaused = false // User explicitly played
        }
        if isPlaying, seekError != nil { retryCatalogPlayback(); return }
        saveVideoPlaybackState()
        updateNowPlayingInfo()
    }
    
    private func seekToTime(_ time: Double) {
        guard time.isFinite, abs(time) < Double(Int64.max) / 600,
              let player, let item = player.currentItem else { return }
        if seekError != nil {
            isPlaying = wasPlayingBeforeBackground && !userIntentionallyPaused && !userPausedFromLockScreen && !isInterrupted
        }
        let target = max(0, time)
        retrySeekPosition = target
        seekError = nil
        isSeeking = true
        currentTime = target
        player.pause()
        if item.status == .readyToPlay { seekAfterCatalogRetry(player) }
        else { observeCatalogRetryReadiness() }
        updateNowPlayingInfo()
    }

    private func skipBackward(minutes: Int) {
        if let target = retrySeekPosition {
            seekToTime(target - Double(minutes * 60))
            return
        }
        guard let player else { return }
        let position = player.currentTime().seconds
        guard position.isFinite else { return }
        let target = max(0, position - Double(minutes * 60))
        seekToTime(round(target / 900) * 900)
    }

    private func skipForward(minutes: Int) {
        if let target = retrySeekPosition {
            seekToTime(target + Double(minutes * 60))
            return
        }
        guard let player else { return }
        let position = player.currentTime().seconds
        guard position.isFinite else { return }
        let amount = Double(minutes * 60)
        let requested = position + amount
        let target = minutes == 15 || minutes == 30 ? round(requested / 900) * 900 : requested
        let length = player.currentItem?.duration.seconds ?? .nan
        if length.isFinite && length > 0 && (length - position <= amount || target >= length) {
            onVideoEnd()
            return
        }
        seekToTime(target)
    }

    private func loadVideoURL(for identifier: String) async -> URL? {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = result.firstObject else { return nil }
        return await PhotosVideoURLRequest.load(asset, networkAllowed: true, timeout: 10)
    }

    // MARK: - Bookmark Functions

    private func updateBookmarkState() {
        isBookmarked = bookmarkManager.hasBookmark(videoIdentifier: assetIdentifier, timestamp: currentTime)
    }
}

#Preview {
    VideoPlayerView()
}

/// Chooses a durable position and its associated listener intent before the item is ready.
private enum VideoPlaybackRestoration {
    static func target(slot: PlaybackState?, synced: Double, syncedDate: Date?, duration: Double) -> (position: Double, playing: Bool)? {
        let validSlot = slot.flatMap { state in
            state.position.isFinite && state.position >= 0 && state.position < Double(Int64.max) / 600 ? state : nil
        }
        if let state = validSlot, (syncedDate ?? .distantPast) <= state.timestamp {
            return (state.position, state.wasPlaying)
        }
        if synced.isFinite, synced > 5, synced < Double(Int64.max) / 600,
           !(duration.isFinite && duration > 0 && synced > duration - 10) {
            return (synced, true)
        }
        return validSlot.map { ($0.position, $0.wasPlaying) }
    }
}

/// Owns block-based NotificationCenter tokens so a SwiftUI view can remove them.
final class NotificationObserverBag {
    private var tokens: [NSObjectProtocol] = []
    func add(_ token: NSObjectProtocol) { tokens.append(token) }
    func removeAll() {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens.removeAll()
    }
    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}
