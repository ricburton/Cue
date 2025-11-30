//
//  AudioPlayerView.swift
//  Cue
//
//  Full-screen audio player for imported audio files with visualizations
//

import SwiftUI
import AVFoundation
import MediaPlayer

struct AudioPlayerView: View {
    let file: AudioFile
    let allFiles: [AudioFile]
    let onDismiss: () -> Void
    let onFileChange: ((AudioFile) -> Void)?

    @StateObject private var bookmarkManager = BookmarkManager.shared
    @StateObject private var audioAnalyzer = AudioAnalyzer()
    @State private var player: AVPlayer?
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isDragging = false
    @State private var isBookmarked = false
    @State private var longPressedBookmarkId: UUID?
    @State private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @State private var timeObserver: Any?
    @State private var selectedVisualizerIndex: Int = UserDefaults.standard.integer(forKey: "selectedVisualizerIndex")

    private var fileIdentifier: String {
        "audio_\(file.id)"
    }

    private var currentFileIndex: Int? {
        allFiles.firstIndex(where: { $0.id == file.id })
    }

    private var hasPreviousFile: Bool {
        guard let index = currentFileIndex else { return false }
        return index > 0
    }

    private var hasNextFile: Bool {
        guard let index = currentFileIndex else { return false }
        return index < allFiles.count - 1
    }

    private func isLandscape(geometry: GeometryProxy) -> Bool {
        geometry.size.width > geometry.size.height
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // Background
                Color.black.ignoresSafeArea()

                // Background gradient based on artwork or default
                if let artwork = file.artwork {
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
                            Color.purple.opacity(0.3),
                            Color.black.opacity(0.8)
                        ]),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea()
                }

                // Content layout
                if isLandscape(geometry: geometry) {
                    landscapeLayout(geometry: geometry)
                } else {
                    portraitLayout(geometry: geometry)
                }
            }
        }
        .onAppear {
            setupPlayer()
            setupRemoteControls()
            restorePlaybackProgress()
            duration = file.duration
        }
        .onDisappear {
            savePlaybackProgress()
            stopPlayer()
        }
        .onChange(of: currentTime) { oldValue, newValue in
            updateBookmarkState()

            // Save playback state for restoration
            PlaybackStateManager.shared.saveAudioFilePlayback(
                file: file,
                position: newValue,
                isPlaying: isPlaying
            )

            // Auto-save progress every 10 seconds
            if Int(newValue) % 10 == 0 && Int(newValue) != Int(oldValue) {
                savePlaybackProgress()
            }
        }
        .onChange(of: selectedVisualizerIndex) { _, newValue in
            UserDefaults.standard.set(newValue, forKey: "selectedVisualizerIndex")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            PlaybackStateManager.shared.saveImmediately()
            if isPlaying {
                backgroundTask = UIApplication.shared.beginBackgroundTask {
                    UIApplication.shared.endBackgroundTask(backgroundTask)
                    backgroundTask = .invalid
                }
                print("AudioPlayer: Started background task for audio playback")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTask = .invalid
                print("AudioPlayer: Ended background task")
            }
        }
    }

    // MARK: - Portrait Layout

    private func portraitLayout(geometry: GeometryProxy) -> some View {
        VStack(spacing: 16) {
            // Back button
            HStack {
                Button(action: {
                    savePlaybackProgress()
                    onDismiss()
                }) {
                    Image(systemName: "chevron.down")
                        .font(.title2)
                        .foregroundColor(.white)
                        .padding()
                }
                Spacer()
            }

            // Visualizer
            AudioVisualizerView(
                analyzer: audioAnalyzer,
                selectedIndex: $selectedVisualizerIndex
            )
            .frame(height: geometry.size.height * 0.35)
            .cornerRadius(16)
            .padding(.horizontal)

            // Track info
            VStack(spacing: 8) {
                Text(file.title)
                    .font(.title3)
                    .fontWeight(.semibold)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                if let artist = file.artist {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.7))
                }
            }
            .padding(.horizontal)

            Spacer()

            // Bookmark controls - circle heart with navigation
            BookmarkControls(
                videoIdentifier: fileIdentifier,
                currentTime: currentTime,
                isBookmarked: isBookmarked,
                hasNextBookmark: bookmarkManager.nextBookmark(videoIdentifier: fileIdentifier, afterTimestamp: currentTime) != nil,
                hasPreviousBookmark: bookmarkManager.previousBookmark(videoIdentifier: fileIdentifier, beforeTimestamp: currentTime) != nil,
                onToggleBookmark: toggleBookmark,
                onPreviousBookmark: goToPreviousBookmark,
                onNextBookmark: goToNextBookmark
            )
            .padding(.horizontal)

            // Bookmarks list - horizontal scroll like SoundCloud
            if !bookmarkManager.bookmarks(for: fileIdentifier).isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(bookmarkManager.bookmarks(for: fileIdentifier)) { bookmark in
                            Button(action: {
                                if longPressedBookmarkId == bookmark.id {
                                    withAnimation {
                                        longPressedBookmarkId = nil
                                    }
                                } else {
                                    seek(to: bookmark.timestamp)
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

            // Scrubber
            SimpleScrubberView(
                currentTime: $currentTime,
                duration: duration,
                isDragging: $isDragging,
                onSeek: seek
            )
            .padding(.horizontal)

            // Playback controls
            AudioPlayerControls(
                isPlaying: isPlaying,
                onPlayPause: togglePlayPause,
                onSkipBackward: { skipBackward(minutes: $0) },
                onSkipForward: { skipForward(minutes: $0) }
            )
            .padding(.horizontal)
            .padding(.bottom, 32)
        }
    }

    // MARK: - Landscape Layout

    private func landscapeLayout(geometry: GeometryProxy) -> some View {
        HStack(spacing: 0) {
            // Left side: Visualizer (65%)
            VStack {
                AudioVisualizerView(
                    analyzer: audioAnalyzer,
                    selectedIndex: $selectedVisualizerIndex
                )
                .cornerRadius(16)
                .padding()
            }
            .frame(width: geometry.size.width * 0.65)

            // Right side: Controls (35%)
            VStack(spacing: 8) {
                // Back button
                HStack {
                    Spacer()
                    Button(action: {
                        savePlaybackProgress()
                        onDismiss()
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .padding()
                }

                // Track info
                VStack(spacing: 4) {
                    Text(file.title)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    if let artist = file.artist {
                        Text(artist)
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.7))
                    }
                }
                .padding(.horizontal)

                // Bookmark controls - circle heart with navigation
                BookmarkControls(
                    videoIdentifier: fileIdentifier,
                    currentTime: currentTime,
                    isBookmarked: isBookmarked,
                    hasNextBookmark: bookmarkManager.nextBookmark(videoIdentifier: fileIdentifier, afterTimestamp: currentTime) != nil,
                    hasPreviousBookmark: bookmarkManager.previousBookmark(videoIdentifier: fileIdentifier, beforeTimestamp: currentTime) != nil,
                    onToggleBookmark: toggleBookmark,
                    onPreviousBookmark: goToPreviousBookmark,
                    onNextBookmark: goToNextBookmark
                )

                // Bookmarks list - vertical scrolling for landscape
                if !bookmarkManager.bookmarks(for: fileIdentifier).isEmpty {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 8) {
                            ForEach(bookmarkManager.bookmarks(for: fileIdentifier)) { bookmark in
                                Button(action: {
                                    if longPressedBookmarkId == bookmark.id {
                                        withAnimation {
                                            longPressedBookmarkId = nil
                                        }
                                    } else {
                                        seek(to: bookmark.timestamp)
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
                    .frame(maxHeight: 100)
                }

                Spacer()

                // Scrubber
                SimpleScrubberView(
                    currentTime: $currentTime,
                    duration: duration,
                    isDragging: $isDragging,
                    onSeek: seek
                )
                .padding(.horizontal, 8)

                // Playback controls
                AudioPlayerControls(
                    isPlaying: isPlaying,
                    onPlayPause: togglePlayPause,
                    onSkipBackward: { skipBackward(minutes: $0) },
                    onSkipForward: { skipForward(minutes: $0) }
                )
                .padding(.bottom, 16)
            }
            .frame(width: geometry.size.width * 0.35)
        }
    }

    // MARK: - Player Setup

    private func setupPlayer() {
        guard let url = AudioFileService.shared.resolveURL(for: file) else {
            print("AudioPlayer: Failed to resolve URL for \(file.title)")
            return
        }

        // Start accessing security-scoped resource
        let accessing = url.startAccessingSecurityScopedResource()
        if !accessing {
            print("AudioPlayer: Failed to access security-scoped resource")
        }

        let playerItem = AVPlayerItem(url: url)
        player = AVPlayer(playerItem: playerItem)

        // Configure for background playback
        if #available(iOS 16.0, *) {
            player?.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        }

        // Add time observer
        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = player?.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [self] time in
            guard !isDragging else { return }
            currentTime = time.seconds

            // Update audio analyzer
            Task { @MainActor [audioAnalyzer] in
                audioAnalyzer.update()
            }
        }

        // Start playback
        player?.play()
        isPlaying = true

        print("AudioPlayer: Started playing \(file.title)")
    }

    private func stopPlayer() {
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }

        player?.pause()
        player = nil

        // Clean up remote controls
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.togglePlayPauseCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil

        // Stop accessing security-scoped resource
        if let url = AudioFileService.shared.resolveURL(for: file) {
            url.stopAccessingSecurityScopedResource()
        }

        // End background task if running
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    // MARK: - Remote Controls

    private func setupRemoteControls() {
        // Activate audio session
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            print("AudioPlayer: Audio session activated")
        } catch {
            print("AudioPlayer: Failed to activate audio session: \(error)")
        }

        let commandCenter = MPRemoteCommandCenter.shared()

        // Remove existing targets
        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.togglePlayPauseCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)

        // Enable commands
        commandCenter.playCommand.isEnabled = true
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.isEnabled = true

        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: 300), NSNumber(value: 900)]
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: 300), NSNumber(value: 900)]

        commandCenter.playCommand.addTarget { _ in
            self.player?.play()
            self.isPlaying = true
            self.updateNowPlayingInfo()
            return .success
        }

        commandCenter.pauseCommand.addTarget { _ in
            self.player?.pause()
            self.isPlaying = false
            self.updateNowPlayingInfo()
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
        nowPlayingInfo[MPMediaItemPropertyTitle] = file.title
        nowPlayingInfo[MPMediaItemPropertyArtist] = file.artist ?? "Unknown Artist"
        nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0

        if let artwork = file.artwork {
            let artworkImage = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
            nowPlayingInfo[MPMediaItemPropertyArtwork] = artworkImage
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }

    // MARK: - Playback Controls

    private func togglePlayPause() {
        if isPlaying {
            player?.pause()
        } else {
            player?.play()
        }
        isPlaying.toggle()
        updateNowPlayingInfo()
    }

    private func seek(to time: Double) {
        let cmTime = CMTime(seconds: time, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = time
        updateNowPlayingInfo()
    }

    private func skipForward(minutes: Int) {
        let newTime = min(currentTime + Double(minutes * 60), duration)
        seek(to: newTime)
    }

    private func skipBackward(minutes: Int) {
        let newTime = max(currentTime - Double(minutes * 60), 0)
        seek(to: newTime)
    }

    // MARK: - Track Navigation

    private func goToPreviousFile() {
        guard let currentIndex = currentFileIndex, currentIndex > 0 else { return }
        let previousFile = allFiles[currentIndex - 1]
        savePlaybackProgress()
        onFileChange?(previousFile)
    }

    private func goToNextFile() {
        guard let currentIndex = currentFileIndex, currentIndex < allFiles.count - 1 else { return }
        let nextFile = allFiles[currentIndex + 1]
        savePlaybackProgress()
        onFileChange?(nextFile)
    }

    // MARK: - Bookmarks

    private func updateBookmarkState() {
        isBookmarked = bookmarkManager.hasBookmark(videoIdentifier: fileIdentifier, timestamp: currentTime)
    }

    private func toggleBookmark() {
        if isBookmarked {
            if let bookmark = bookmarkManager.bookmarks(for: fileIdentifier).first(where: { abs($0.timestamp - currentTime) < 1 }) {
                bookmarkManager.removeBookmark(bookmark)
            }
        } else {
            bookmarkManager.addBookmark(videoIdentifier: fileIdentifier, timestamp: currentTime)
        }
        updateBookmarkState()
    }

    private func goToPreviousBookmark() {
        if let bookmark = bookmarkManager.previousBookmark(videoIdentifier: fileIdentifier, beforeTimestamp: currentTime) {
            seek(to: bookmark.timestamp)
        }
    }

    private func goToNextBookmark() {
        if let bookmark = bookmarkManager.nextBookmark(videoIdentifier: fileIdentifier, afterTimestamp: currentTime) {
            seek(to: bookmark.timestamp)
        }
    }

    // MARK: - Playback Progress

    private func savePlaybackProgress() {
        bookmarkManager.savePlaybackProgress(videoIdentifier: fileIdentifier, timestamp: currentTime)
        print("AudioPlayer: Saved progress at \(Int(currentTime))s")
    }

    private func restorePlaybackProgress() {
        let savedProgress = bookmarkManager.getPlaybackProgress(videoIdentifier: fileIdentifier)
        if savedProgress > 0 {
            seek(to: savedProgress)
            print("AudioPlayer: Restored progress to \(Int(savedProgress))s")
        }
    }

    // MARK: - Formatting

    private func formatTimestamp(_ timestamp: TimeInterval) -> String {
        let hours = Int(timestamp) / 3600
        let minutes = (Int(timestamp) % 3600) / 60
        let seconds = Int(timestamp) % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }
}
