//
//  AudioPlayerView.swift
//  Cue
//
//  Refined full-screen audio player with Liquid Glass aesthetics
//

import SwiftUI
import Combine
import AVFoundation
import MediaPlayer

struct AudioPlayerView: View {
    let file: AudioFile
    let allFiles: [AudioFile]
    let onDismiss: () -> Void
    let onFileChange: ((AudioFile) -> Void)?

    @StateObject private var bookmarkManager = BookmarkManager.shared
    /// Held, not observed: only the visualiser subviews observe the analyzer, so its updates
    /// don't redraw the whole player (blurred artwork, bookmark lists) several times a second.
    /// The holder never publishes; @StateObject just creates it once.
    @StateObject private var analyzerHolder = AudioAnalyzerHolder()
    private var audioAnalyzer: AudioAnalyzer { analyzerHolder.analyzer }
    @State private var player: AVPlayer?
    @State private var trackID: TrackIDState?
    @State private var showTracklistImport = false
    @State private var namingMoment: VideoBookmark?
    @State private var draftMomentName = ""
    @ObservedObject private var highlights = HighlightsMode.shared
    @State private var debugTracklist = ""
    @State private var trackIDTask: Task<Void, Never>?
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isDragging = false
    @State private var isBookmarked = false
    @State private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?
    @State private var retryStatusObserver: NSKeyValueObservation?
    @State private var retrySeekPosition: Double?
    @State private var retryGeneration = UUID()
    @State private var seekWatchdog: Task<Void, Never>?
    @State private var seekError: String?
    @State private var retryPlayIntent: Bool?
    /// True when this view took over a live player from NowPlayingSession (reopened from the
    /// mini player): it keeps its position rather than restoring saved progress.
    @State private var adoptedFromSession = false
    @State private var instanceID = UUID()
    /// Only for the queue ("Up next"); the session publishes nothing else while this view plays.
    @ObservedObject private var session = NowPlayingSession.shared
    /// The security-scoped URL this view (or a handed-back session) started accessing.
    @State private var accessedURL: URL?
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
                    // The mix's own colour (same as its generated cover), fading to black.
                    let (tint, _) = GeneratedMixArtwork.colors(seed: file.catalogItem?.sha256 ?? file.id)
                    LinearGradient(
                        gradient: Gradient(colors: [
                            Color(uiColor: tint).opacity(0.45),
                            Color.black.opacity(0.85)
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
        .onReceive(CatalogMediaTransfer.shared.$states) { states in
            if let item = file.catalogItem, states[item.id]?.phase == .saving,
               player?.currentItem?.status == .failed {
                retryCatalogPlayback()
            }
        }
        #if DEBUG
        .task {
            // CUE_TRACKID_AFTER=<s>: runs "What's this track?" (Simulator checks of the banner).
            if ProcessInfo.processInfo.environment["CUE_HIGHLIGHTS"] != nil {
                // CUE_HIGHLIGHTS=1: starts Highlights once the player is up.
                try? await Task.sleep(for: .seconds(3))
                if let start = HighlightsMode.shared.start(identifier: fileIdentifier, at: currentTime) { seek(to: start) }
            }
            if let sample = ProcessInfo.processInfo.environment["CUE_TRACKLIST_SAMPLE"] {
                // CUE_TRACKLIST_SAMPLE=<text with \n>: opens Paste Tracklist prefilled.
                debugTracklist = sample.replacingOccurrences(of: "\\n", with: "\n")
                try? await Task.sleep(for: .seconds(3))
                showTracklistImport = true
            }
            guard let after = ProcessInfo.processInfo.environment["CUE_TRACKID_AFTER"].flatMap(Double.init) else { return }
            try? await Task.sleep(for: .seconds(after))
            identifyTrack()
        }
        #endif
        .onDisappear {
            trackIDTask?.cancel()
            CueHandoff.shared.playerClosed(fileIdentifier)
        }
        .task { CueHandoff.shared.playerOpened(fileIdentifier) }
        .onReceive(NotificationCenter.default.publisher(for: .cueHandoffSeek)) { note in
            // Handoff for this mix while it's open here: jump to where the other device was.
            guard let id = note.userInfo?["libraryID"] as? String, let time = note.userInfo?["time"] as? TimeInterval,
                  MomentsMediaIdentity.canonicalIdentifier(fileIdentifier) == id else { return }
            seek(to: time)
        }
        .onAppear {
            duration = file.duration
            setupPlayer()
            setupRemoteControls()
        }
        .onDisappear {
            savePlaybackProgress()
            // Closing a playing mix keeps the music going (mini player), like Apple Music.
            if isPlaying, retrySeekPosition == nil, let player, NowPlayingSession.shared.isForeground(instanceID) {
                handOffToSession(player)
            } else {
                stopPlayer()
                // Really closed (not handed to the mini player): highlights end with it.
                HighlightsMode.shared.stop(identifier: fileIdentifier)
            }
            NowPlayingSession.shared.releaseForeground(instanceID)
        }
        .onChange(of: currentTime) { oldValue, newValue in
            updateBookmarkState()
            guard canSavePlaybackPosition else { return }
            ListeningLog.shared.observe(mix: fileIdentifier, title: file.title, position: newValue, playing: isPlaying)
            if player != nil { CueHandoff.shared.update(identifier: fileIdentifier, title: file.title, position: newValue) }
            if !isDragging, let jump = HighlightsMode.shared.jumpTarget(identifier: fileIdentifier, time: newValue) {
                SleepTimer.shared.noteJump(identifier: fileIdentifier, to: jump)
                seek(to: jump)
                return
            }
            if isPlaying { SleepTimer.shared.checkTrackEnd(identifier: fileIdentifier, time: newValue) }

            saveCurrentPlaybackState()

            // Auto-save progress every 10 seconds
            if Int(newValue) % 10 == 0 && Int(newValue) != Int(oldValue) {
                savePlaybackProgress()
            }
        }
        .onChange(of: isPlaying) { _, _ in saveCurrentPlaybackState() }
        // A light tap confirms a saved moment without looking at the screen.
        .sensoryFeedback(.impact(weight: .light), trigger: isBookmarked) { _, saved in saved }
        .onReceive(NotificationCenter.default.publisher(for: .cueSleepTimerFired)) { _ in
            guard let player, isPlaying else { return }
            SleepTimer.fadeOutAndPause(player) {
                // The level may have been measured (or the setting changed) during the fade.
                player.volume = SoundCheck.volume(for: fileIdentifier)
                isPlaying = false
                savePlaybackProgress()
                updateNowPlayingInfo()
            }
        }
        .onChange(of: currentMoment) { _, _ in updateNowPlayingInfo() }
        .alert("Name This Moment", isPresented: Binding(get: { namingMoment != nil }, set: { if !$0 { namingMoment = nil } })) {
            TextField("e.g. the sunrise drop", text: $draftMomentName)
            Button("Save") { if let namingMoment { bookmarkManager.setName(draftMomentName, for: namingMoment) }; namingMoment = nil }
            if let namingMoment, bookmarkManager.name(for: namingMoment) != nil {
                Button("Remove Name", role: .destructive) { bookmarkManager.setName("", for: namingMoment); self.namingMoment = nil }
            }
            Button("Cancel", role: .cancel) { namingMoment = nil }
        } message: {
            Text("Names show while the mix plays and sync to your other devices.")
        }
        .sheet(isPresented: $showTracklistImport) {
            TracklistImportSheet(identifier: fileIdentifier, title: file.title, duration: duration, initialText: debugTracklist)
        }
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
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
                }
                if let trackID {
                    TrackIDBanner(state: trackID, onSave: saveIdentifiedTrack) { dismissTrackID() }
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 64)
        }
        .animation(.spring(duration: 0.3), value: trackID)
        .onReceive(NotificationCenter.default.publisher(for: .cueSoundCheckChanged)) { _ in
            // Switched on: measures this mix now if it never was.
            if let player { SoundCheck.apply(to: player, identifier: fileIdentifier, localURL: AudioFileService.shared.resolveURL(for: file)) }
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
            // Back button - refined glass style
            HStack {
                Button(action: {
                    savePlaybackProgress()
                    onDismiss()
                }) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.white.opacity(0.8))
                        .frame(width: 44, height: 44)
                        .background(
                            Circle()
                                .fill(.ultraThinMaterial)
                                .opacity(0.6)
                        )
                }
                .padding(.leading, 16)
                Spacer()
                Button { identifyTrack() } label: {
                    Image(systemName: "shazam.logo")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundColor(.white.opacity(0.8))
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(.ultraThinMaterial).opacity(0.6))
                }
                .accessibilityLabel("What's this track?")
                RoutePickerButton()
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(.ultraThinMaterial).opacity(0.6))
                    .accessibilityLabel("Play on another device")
                SleepTimerButton(trackEnd: nextNamedMoment.map { (fileIdentifier, $0) })
                    .padding(.trailing, 16)
            }

            // Visualizer with refined container
            AudioVisualizerView(
                analyzer: audioAnalyzer,
                selectedIndex: $selectedVisualizerIndex
            )
            .frame(height: geometry.size.height * 0.32)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.2), Color.white.opacity(0.05)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.5
                    )
            )
            .shadow(color: .black.opacity(0.3), radius: 16, x: 0, y: 8)
            .padding(.horizontal, 16)

            // Track info - refined typography
            VStack(spacing: 8) {
                Text(file.title)
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                if let artist = file.artist {
                    Text(artist)
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.6))
                }

                tracklistMenu

                if session.queue.isEmpty, CuePreferences.autoplayNext, let index = currentFileIndex, index + 1 < allFiles.count {
                    // Not queued: what autoplay will play next, shown quieter.
                    Label("Then: \(allFiles[index + 1].title)", systemImage: "arrow.turn.down.right")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                        .padding(.top, 4)
                }
                if let next = session.queue.first {
                    HStack(spacing: 6) {
                        Image(systemName: "text.line.first.and.arrowtriangle.forward")
                        Text("Up next: \(next.title)").lineLimit(1)
                        if session.queue.count > 1 { Text("+\(session.queue.count - 1)").foregroundColor(.white.opacity(0.5)) }
                        Button { session.removeFromQueue(next) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.5))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(next.title) from Up Next")
                    }
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.75))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(.ultraThinMaterial).opacity(0.6))
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 20)

            Spacer()

            // Bookmark controls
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

            // Bookmarks list - refined chip styling
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(bookmarkManager.bookmarks(for: fileIdentifier)) { bookmark in
                        bookmarkChip(bookmark)
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 48)

            // Scrubber
            SimpleScrubberView(
                currentTime: $currentTime,
                duration: duration,
                isDragging: $isDragging,
                onSeek: seek
            )
            .padding(.horizontal, 16)

            // Playback controls
            AudioPlayerControls(
                isPlaying: isPlaying,
                onPlayPause: togglePlayPause,
                onSkipBackward: { skipBackward(minutes: $0) },
                onSkipForward: { skipForward(minutes: $0) }
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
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
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.2), Color.white.opacity(0.05)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.5
                        )
                )
                .shadow(color: .black.opacity(0.3), radius: 16, x: 0, y: 8)
                .padding(16)
            }
            .frame(width: geometry.size.width * 0.65)

            // Right side: Controls (35%)
            VStack(spacing: 10) {
                // Back button - refined style
                HStack {
                    Spacer()
                    Button { identifyTrack() } label: {
                        Image(systemName: "shazam.logo")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.white.opacity(0.7))
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(.ultraThinMaterial).opacity(0.6))
                    }
                    .accessibilityLabel("What's this track?")
                    .padding(.top, 8)
                    RoutePickerButton()
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(.ultraThinMaterial).opacity(0.6))
                        .accessibilityLabel("Play on another device")
                        .padding(.top, 8)
                    SleepTimerButton(trackEnd: nextNamedMoment.map { (fileIdentifier, $0) })
                        .scaleEffect(0.8)
                        .padding(.top, 8)
                    Button(action: {
                        savePlaybackProgress()
                        onDismiss()
                    }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.white.opacity(0.7))
                            .frame(width: 32, height: 32)
                            .background(
                                Circle()
                                    .fill(.ultraThinMaterial)
                                    .opacity(0.6)
                            )
                    }
                    .padding(.trailing, 12)
                    .padding(.top, 8)
                }

                // Track info - refined typography
                VStack(spacing: 6) {
                    Text(file.title)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    if let artist = file.artist {
                        Text(artist)
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundColor(.white.opacity(0.6))
                    }
                    tracklistMenu
                }
                .padding(.horizontal, 12)

                // Bookmark controls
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
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(bookmarkManager.bookmarks(for: fileIdentifier)) { bookmark in
                            bookmarkChip(bookmark)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(height: 80)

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
                .padding(.bottom, 20)
            }
            .frame(width: geometry.size.width * 0.35)
        }
    }

    // MARK: - Player Setup

    private func setupPlayer(automaticallyPlay: Bool = true) {
        // Consumed first, so a path that returns early (take back, unresolvable file) can't leave
        // it set for a mix opened by hand later.
        let fadeInOnStart = PlaybackFade.fadeNextStart
        PlaybackFade.fadeNextStart = false
        NowPlayingSession.shared.claimForeground(instanceID)
        // Reopened from the mini player: continue with the same live player, no gap.
        if let handed = NowPlayingSession.shared.takeBack(file) {
            player = handed.player
            accessedURL = handed.accessedURL
            adoptedFromSession = true
            isPlaying = handed.playIntent
            retrySeekPosition = handed.pendingPosition
            seekError = handed.error
            retryPlayIntent = handed.error != nil ? handed.playIntent : nil
            let position = handed.player.currentTime().seconds
            if position.isFinite { currentTime = position }
            let length = handed.player.currentItem?.duration.seconds ?? 0
            if length.isFinite, length > 0 { duration = length }
            observe(handed.player)
            if handed.pendingPosition != nil, handed.error == nil { observeSeekReadiness(handed.player) }
            return
        }
        // Another mix was playing in the background; one at a time.
        NowPlayingSession.shared.stop()
        adoptedFromSession = false
        seekError = nil
        if automaticallyPlay {
            isPlaying = true
            retryPlayIntent = nil
            restorePlaybackProgress()
        }
        guard let url = AudioFileService.shared.resolveURL(for: file) else {
            retryPlayIntent = isPlaying
            isPlaying = false
            seekError = "Couldn’t open this mix. Try again or reimport it."
            print("AudioPlayer: Failed to resolve URL for \(file.title)")
            return
        }

        // Start accessing security-scoped resource
        let accessing = url.startAccessingSecurityScopedResource()
        if !accessing {
            print("AudioPlayer: Failed to access security-scoped resource")
        }
        accessedURL = accessing ? url : nil

        let playerItem = file.catalogItem.map { CatalogMediaTransfer.shared.playerItem(for: $0) } ?? AVPlayerItem(url: url)
        player = CuePlaybackPlayer(playerItem: playerItem)
        guard let observedPlayer = player else { return }
        // Sound Check: loud rips are turned down to a common level (measured once, locally).
        SoundCheck.apply(to: observedPlayer, identifier: fileIdentifier, localURL: url)
        if fadeInOnStart {
            // Reached by the last mix ending on its own: ease in rather than start at full volume.
            let identifier = fileIdentifier
            PlaybackFade.fadeIn(observedPlayer) { SoundCheck.volume(for: identifier) }
        }
        #if DEBUG
        // CUE_SILENT=1: Simulator checks play without sound on the host Mac.
        if ProcessInfo.processInfo.environment["CUE_SILENT"] != nil { observedPlayer.isMuted = true }
        #endif
        observe(observedPlayer)

        // Initial playback, including zero, waits for readiness and a confirmed position.
        // Retry owns the same admission path in its caller; mini-player take-back returns above.
        if automaticallyPlay { observeSeekReadiness(observedPlayer) }

        print("AudioPlayer: Preparing \(file.title)")
    }

    /// Time and end-of-mix observers for this view's player.
    private func observe(_ observedPlayer: AVPlayer) {
        let playerItem = observedPlayer.currentItem

        // Configure for background playback
        if #available(iOS 16.0, *) {
            player?.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        }

        // Add time observer
        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = observedPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [self, weak observedPlayer] _ in
            Task { @MainActor in
                guard let observedPlayer else { return }
                recordPlaybackTime(from: observedPlayer)
                audioAnalyzer.update()
            }
        }

        // Add end of playback observer for auto-advance
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: playerItem,
            queue: .main
        ) { [self, weak observedPlayer] _ in
            guard let observedPlayer, player === observedPlayer else { return }
            if SleepTimer.shared.consumeEndOfMix() {
                setPlaybackIntent(false)
                savePlaybackProgress()
                return
            }
            // A queued mix (Library → Play Next / Add to Queue) comes first; it was chosen
            // explicitly, so it plays even with autoplay off.
            if let queued = NowPlayingSession.shared.dequeueNext(), queued.id != file.id {
                savePlaybackProgress()
                PlaybackFade.fadeNextStart = true
                onFileChange?(queued)
                return
            }
            // Autoplay off (Settings): stop at the end of this mix.
            if !CuePreferences.autoplayNext {
                setPlaybackIntent(false)
                savePlaybackProgress()
                return
            }
            print("🎵 Audio track finished - will auto-advance")
            goToNextFile(automatically: true)
        }
    }

    /// Gives the still-playing player to NowPlayingSession instead of stopping it.
    private func handOffToSession(_ livePlayer: AVPlayer) {
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        player?.currentItem?.cancelPendingSeeks()
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        if let observer = timeObserver {
            livePlayer.removeTimeObserver(observer)
            timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player = nil
        NowPlayingSession.shared.adopt(player: livePlayer, file: file, allFiles: allFiles,
                                       accessedURL: accessedURL)
        accessedURL = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    private func stopPlayer() {
        CueHandoff.shared.stop(identifier: fileIdentifier)
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        player?.currentItem?.cancelPendingSeeks()
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        retrySeekPosition = nil
        seekError = nil
        retryPlayIntent = nil
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }

        // Remove end of playback observer
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }

        player?.pause()
        player = nil

        // Clean up remote controls, unless a newer player (the next mix, which can appear
        // before this one disappears) now owns them.
        if NowPlayingSession.shared.isForeground(instanceID) {
            let commandCenter = MPRemoteCommandCenter.shared()
            commandCenter.playCommand.removeTarget(nil)
            commandCenter.pauseCommand.removeTarget(nil)
            commandCenter.togglePlayPauseCommand.removeTarget(nil)
            commandCenter.skipForwardCommand.removeTarget(nil)
            commandCenter.skipBackwardCommand.removeTarget(nil)
            commandCenter.nextTrackCommand.removeTarget(nil)
            commandCenter.previousTrackCommand.removeTarget(nil)
            commandCenter.bookmarkCommand.removeTarget(nil)
            commandCenter.bookmarkCommand.isEnabled = false

            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }

        // Stop accessing security-scoped resource
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil

        // End background task if running
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    private func recordPlaybackTime(from observedPlayer: AVPlayer) {
        guard player === observedPlayer, !isDragging, retrySeekPosition == nil, seekError == nil,
              observedPlayer.currentItem?.status == .readyToPlay else { return }
        // Read the live clock: an observer callback queued before the retry seek
        // can arrive after it completes with an obsolete zero timestamp.
        let position = observedPlayer.currentTime().seconds
        guard position.isFinite, position >= 0 else { return }
        currentTime = position
    }

    private func retryCatalogPlayback() {
        let position = retrySeekPosition ?? currentTime
        let target = position.isFinite ? max(0, position) : 0
        let shouldPlay = retryPlayIntent ?? isPlaying
        stopPlayer()
        retrySeekPosition = target
        isPlaying = shouldPlay
        setupPlayer(automaticallyPlay: false)
        setupRemoteControls()
        guard let replacement = player, replacement.currentItem != nil else {
            retryPlayIntent = shouldPlay
            isPlaying = false
            seekError = seekError ?? "Couldn’t load this mix. Try again."
            return
        }
        observeSeekReadiness(replacement)
    }

    private func observeSeekReadiness(_ replacement: AVPlayer) {
        guard player === replacement, let item = replacement.currentItem else { return }
        retryGeneration = UUID()
        let generation = retryGeneration
        seekWatchdog?.cancel()
        retryStatusObserver?.invalidate()
        seekWatchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            failSeek(replacement, generation: generation, message: "Couldn’t prepare this mix. Try again.")
        }
        retryStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak replacement] item, _ in
            DispatchQueue.main.async {
                guard let replacement, self.player === replacement,
                      self.retryGeneration == generation else { return }
                if item.status == .readyToPlay {
                    self.seekAfterCatalogRetry(replacement)
                } else if item.status == .failed {
                    self.failSeek(replacement, generation: generation, message: "Couldn’t read this mix. Try again.")
                }
            }
        }
    }

    private func failSeek(_ replacement: AVPlayer, generation: UUID, message: String) {
        guard player === replacement, retryGeneration == generation, retrySeekPosition != nil else { return }
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        replacement.currentItem?.cancelPendingSeeks()
        replacement.pause()
        retryPlayIntent = isPlaying
        isPlaying = false
        seekError = message
        updateNowPlayingInfo()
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
            failSeek(replacement, generation: generation, message: "Couldn’t seek in this mix. Try again.")
        }
        item.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            DispatchQueue.main.async {
                guard self.player === replacement, replacement.currentItem === item,
                      self.retryGeneration == generation else { return }
                let actual = item.currentTime().seconds
                guard finished, item.status == .readyToPlay, actual.isFinite, actual >= 0 else {
                    self.failSeek(replacement, generation: generation, message: "Couldn’t seek in this mix. Try again.")
                    return
                }
                self.seekWatchdog?.cancel()
                self.seekWatchdog = nil
                self.seekError = nil
                self.retrySeekPosition = nil
                self.retryPlayIntent = nil
                self.currentTime = actual
                if self.isPlaying { replacement.play() }
                self.saveCurrentPlaybackState()
                self.savePlaybackProgress()
                self.updateNowPlayingInfo()
            }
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
            self.setPlaybackIntent(true)
            return .success
        }

        commandCenter.pauseCommand.addTarget { _ in
            self.setPlaybackIntent(false)
            return .success
        }

        commandCenter.togglePlayPauseCommand.addTarget { _ in
            self.togglePlayPause()
            return .success
        }

        commandCenter.skipForwardCommand.addTarget { _ in
            print("⏩ Lock screen: Skip forward 15 minutes")
            self.skipForward(minutes: 15)
            self.updateNowPlayingInfo()
            return .success
        }

        commandCenter.skipBackwardCommand.addTarget { _ in
            print("⏪ Lock screen: Skip backward 15 minutes")
            self.skipBackward(minutes: 15)
            self.updateNowPlayingInfo()
            return .success
        }

        commandCenter.nextTrackCommand.addTarget { _ in
            // Moment to moment (the mix's tracks), else 5 minutes.
            if let target = self.bookmarkManager.trackTarget(videoIdentifier: self.fileIdentifier, from: self.currentTime, forward: true) {
                self.seek(to: target)
            } else {
                self.skipForward(minutes: 5)
            }
            self.updateNowPlayingInfo()
            return .success
        }

        // "Save Moment" where the system offers a bookmark action (Watch, car, accessories).
        commandCenter.bookmarkCommand.removeTarget(nil)
        commandCenter.bookmarkCommand.isEnabled = true
        commandCenter.bookmarkCommand.localizedTitle = "Save Moment"
        commandCenter.bookmarkCommand.localizedShortTitle = "Moment"
        commandCenter.bookmarkCommand.addTarget { _ in
            if !self.isBookmarked { self.toggleBookmark() }
            return .success
        }

        commandCenter.previousTrackCommand.addTarget { _ in
            if let target = self.bookmarkManager.trackTarget(videoIdentifier: self.fileIdentifier, from: self.currentTime, forward: false) {
                self.seek(to: target)
            } else {
                self.skipBackward(minutes: 5)
            }
            self.updateNowPlayingInfo()
            return .success
        }

        updateNowPlayingInfo()
    }

    /// Named moments as a tracklist: "♪ what's playing" and a menu (jump, Highlights, share,
    /// paste). Used by the portrait and landscape layouts.
    private var tracklistMenu: some View {
        let tracklist = namedMoments
        let nowEntry = tracklist.last { $0.moment.timestamp <= currentTime + 0.5 }
        return Group {
            // Named moments as a tracklist: what's playing now; tap for the list.
            Menu {
                ForEach(tracklist, id: \.moment.id) { entry in
                    Button { seek(to: entry.moment.timestamp) } label: {
                        if entry.moment.id == nowEntry?.moment.id {
                            Label("\(formatTimestamp(entry.moment.timestamp))  \(entry.name)", systemImage: "checkmark")
                        } else {
                            Text("\(formatTimestamp(entry.moment.timestamp))  \(entry.name)")
                        }
                    }
                }
                Divider()
                if bookmarkManager.momentCount(for: fileIdentifier) >= 2 {
                    if highlights.isOn(for: fileIdentifier) {
                        Button { highlights.stop() } label: { Label("Stop Highlights", systemImage: "sparkles") }
                    } else {
                        Button {
                            if let start = highlights.start(identifier: fileIdentifier, at: currentTime) { seek(to: start) }
                        } label: { Label("Play Highlights (45 s of each moment)", systemImage: "sparkles") }
                    }
                }
                if let text = bookmarkManager.tracklistText(videoIdentifier: fileIdentifier, title: file.title) {
                    ShareLink(item: text) { Label("Share Tracklist", systemImage: "square.and.arrow.up") }
                }
                Button { showTracklistImport = true } label: { Label("Paste Tracklist…", systemImage: "list.bullet.clipboard") }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: highlights.isOn(for: fileIdentifier) ? "sparkles" : "music.note")
                    Text(nowEntry?.name ?? (highlights.isOn(for: fileIdentifier) ? "Highlights" : "Tracklist")).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(.pink.opacity(0.9))
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.3), value: nowEntry?.moment.id)
            }
            .accessibilityLabel(nowEntry.map { "Now playing: \($0.name). Tracklist" } ?? "Tracklist")
        }
    }

    /// Named moments in this mix, in order: a hand-made tracklist.
    private var namedMoments: [(moment: VideoBookmark, name: String)] {
        bookmarkManager.namedMoments(for: fileIdentifier)
    }

    /// Where the current track ends: the next named moment after the playhead.
    private var nextNamedMoment: TimeInterval? {
        namedMoments.first { $0.moment.timestamp > currentTime + 1 }?.moment.timestamp
    }

    /// The named moment the playhead is in.
    private var currentMoment: String? {
        bookmarkManager.currentNamedMoment(videoIdentifier: fileIdentifier, at: currentTime)
    }

    private func updateNowPlayingInfo() {
        var nowPlayingInfo = NowPlayingMetadata.info(title: file.title, artist: file.artist, moment: currentMoment)
        nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0

        nowPlayingInfo[MPMediaItemPropertyArtwork] = GeneratedMixArtwork.mediaArtwork(for: file)

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }

    // MARK: - Playback Controls

    private func togglePlayPause() {
        setPlaybackIntent(!isPlaying)
    }

    private func setPlaybackIntent(_ shouldPlay: Bool) {
        SleepTimer.shared.interruptFade()
        isPlaying = shouldPlay
        if retryPlayIntent != nil { retryPlayIntent = shouldPlay }
        if shouldPlay, seekError != nil { retryCatalogPlayback(); return }
        if shouldPlay && retrySeekPosition == nil { player?.play() }
        else { player?.pause() }
        updateNowPlayingInfo()
    }

    private func seek(to time: Double) {
        guard time.isFinite, abs(time) < Double(Int64.max) / 600,
              let player, let item = player.currentItem else { return }
        let target = max(0, time)
        if let intent = retryPlayIntent { isPlaying = intent }
        retryPlayIntent = nil
        retrySeekPosition = target
        seekError = nil
        currentTime = target
        player.pause()
        if item.status == .readyToPlay { seekAfterCatalogRetry(player) }
        else { observeSeekReadiness(player) }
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

    private func goToNextFile(automatically: Bool = false) {
        guard let currentIndex = currentFileIndex, currentIndex < allFiles.count - 1 else { return }
        let nextFile = allFiles[currentIndex + 1]
        savePlaybackProgress()
        if automatically { PlaybackFade.fadeNextStart = true }
        onFileChange?(nextFile)
    }

    // MARK: - Bookmarks

    private func updateBookmarkState() {
        isBookmarked = bookmarkManager.hasBookmark(videoIdentifier: fileIdentifier, timestamp: currentTime)
    }

    // MARK: - Track ID

    /// "What's this track?": ShazamKit on the saved file at the playhead.
    private func identifyTrack() {
        guard let url = AudioFileService.shared.resolveURL(for: file), url.isFileURL else {
            showTrackID(.message("Only mixes saved on this iPhone can be identified. Play it once to save it."), for: 4)
            return
        }
        let time = currentTime
        trackID = .listening
        trackIDTask?.cancel()
        trackIDTask = Task {
            let outcome = await TrackIdentifier.identify(url: url, at: time)
            guard !Task.isCancelled else { return }
            switch outcome {
            case .match(let match): showTrackID(.found(match, at: time), for: 20)
            case .noMatch: showTrackID(.message("No match here. Try again in a moment."), for: 4)
            case .serviceUnavailable: showTrackID(.message("Track ID needs ShazamKit switched on for Cue."), for: 5)
            case .failed(let reason): showTrackID(.message(reason), for: 4)
            }
        }
    }

    private func showTrackID(_ state: TrackIDState, for seconds: Double) {
        trackIDTask?.cancel()
        trackID = state
        trackIDTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, trackID == state else { return }
            trackID = nil
        }
    }

    private func dismissTrackID() {
        trackIDTask?.cancel()
        trackID = nil
    }

    /// Hearts the moment and names it after the track, so it joins the mix's tracklist.
    private func saveIdentifiedTrack() {
        guard case .found(let match, let time) = trackID else { return }
        // Names only the moment at that second, and never replaces a name you gave it.
        let moment = bookmarkManager.addBookmark(videoIdentifier: fileIdentifier, timestamp: time)
        let existing = moment.flatMap { bookmarkManager.name(for: $0) }
        if let moment, existing == nil {
            bookmarkManager.setName([match.artist, match.title].compactMap { $0 }.joined(separator: " – "), for: moment)
        }
        updateBookmarkState()
        if let existing {
            showTrackID(.message("Already saved here as “\(existing)”"), for: 3)
        } else {
            dismissTrackID()
        }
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

    private var canSavePlaybackPosition: Bool {
        retrySeekPosition == nil && seekError == nil && !isDragging &&
        player?.currentItem?.status == .readyToPlay && currentTime.isFinite && currentTime >= 0
    }

    private func saveCurrentPlaybackState() {
        guard canSavePlaybackPosition else { return }
        PlaybackStateManager.shared.saveAudioFilePlayback(file: file, position: currentTime, isPlaying: isPlaying)
    }

    private func savePlaybackProgress() {
        guard canSavePlaybackPosition else { return }
        bookmarkManager.savePlaybackProgress(videoIdentifier: fileIdentifier, timestamp: currentTime)
        print("AudioPlayer: Saved progress at \(Int(currentTime))s")
    }

    private func restorePlaybackProgress() {
        guard !adoptedFromSession else { return }
        let savedProgress = bookmarkManager.getPlaybackProgress(videoIdentifier: fileIdentifier)
        let target = savedProgress.isFinite && savedProgress >= 0 && savedProgress < Double(Int64.max) / 600
            ? savedProgress : 0
        retrySeekPosition = target
        currentTime = target
        if target > 0 { print("AudioPlayer: Preparing resume at \(Int(target))s") }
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

    // MARK: - View Components

    @ViewBuilder
    private func bookmarkChip(_ bookmark: VideoBookmark) -> some View {
        Button(action: { seek(to: bookmark.timestamp) }) {
            ZStack {
                HStack(spacing: 6) {
                    Image(systemName: "heart.fill")
                        .foregroundColor(.red)
                        .font(.system(size: 14))
                    // The moment's name if it has one, otherwise where it is.
                    Text(bookmarkManager.name(for: bookmark) ?? MiniPlayerView.clock(bookmark.timestamp))
                        .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.ultraThinMaterial)
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5)
                    }
                )

            }
        }
        // Long press: name it while it's fresh (a track, a drop), or delete it.
        .contextMenu {
            Button(bookmarkManager.name(for: bookmark) == nil ? "Name…" : "Rename…", systemImage: "pencil") {
                draftMomentName = bookmarkManager.name(for: bookmark) ?? ""
                namingMoment = bookmark
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                bookmarkManager.removeBookmark(bookmark)
                updateBookmarkState()
            }
        }
    }
}

@MainActor
final class AudioAnalyzerHolder: ObservableObject {
    let analyzer = AudioAnalyzer()
}
