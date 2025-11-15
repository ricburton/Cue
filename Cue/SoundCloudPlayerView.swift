//
//  SoundCloudPlayerView.swift
//  Cue
//
//  SoundCloud audio player view
//

import SwiftUI
import AVKit
import AVFoundation
import MediaPlayer

struct SoundCloudPlayerView: View {
    let track: SoundCloudTrack
    let allTracks: [SoundCloudTrack]
    let onDismiss: () -> Void

    @State private var player: AVPlayer?
    @State private var playerItem: AVPlayerItem?
    @State private var timeObserver: Any?
    @State private var rateObserver: NSKeyValueObservation?
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isDragging = false
    @State private var isSeeking = false
    @State private var artwork: UIImage?
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ZStack {
            // Gradient background
            LinearGradient(
                gradient: Gradient(colors: [
                    Color(hex: "1e1e1e"),
                    Color(hex: "121212")
                ]),
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            if let errorMessage = errorMessage {
                // Error state
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 60))
                        .foregroundColor(.orange)
                    Text("Playback Error")
                        .font(.title2)
                        .foregroundColor(.white)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Button("Close") {
                        onDismiss()
                    }
                    .padding()
                }
            } else {
                VStack(spacing: 40) {
                    Spacer()

                    // Artwork
                    ZStack {
                        if let artwork = artwork {
                            Image(uiImage: artwork)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 300, height: 300)
                                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                                .shadow(color: .black.opacity(0.5), radius: 20, x: 0, y: 10)
                        } else {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        gradient: Gradient(colors: [
                                            Color.orange.opacity(0.6),
                                            Color.orange.opacity(0.3)
                                        ]),
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 300, height: 300)
                                .shadow(color: .black.opacity(0.5), radius: 20, x: 0, y: 10)
                                .overlay {
                                    if isLoading {
                                        ProgressView()
                                            .scaleEffect(1.5)
                                            .tint(.white)
                                    } else {
                                        Image(systemName: "waveform")
                                            .font(.system(size: 80))
                                            .foregroundColor(.white.opacity(0.6))
                                    }
                                }
                        }
                    }

                    // Track info
                    VStack(spacing: 8) {
                        Text(track.title)
                            .font(.title2)
                            .fontWeight(.semibold)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal)

                        if let username = track.username {
                            Text(username)
                                .font(.subheadline)
                                .foregroundColor(.white.opacity(0.7))
                        }
                    }

                    Spacer()

                    // Scrubber
                    VStack(spacing: 12) {
                        // Time labels
                        HStack {
                            Text(formatDuration(currentTime))
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.7))
                            Spacer()
                            Text(formatDuration(duration))
                                .font(.caption)
                                .foregroundColor(.white.opacity(0.7))
                        }
                        .padding(.horizontal, 20)

                        // Scrubber slider
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                // Background track
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.white.opacity(0.3))
                                    .frame(height: 8)

                                // Progress track
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.orange)
                                    .frame(width: duration > 0 ? geometry.size.width * CGFloat(currentTime / duration) : 0, height: 8)
                                    .animation(isDragging || isSeeking ? nil : .easeOut(duration: 0.2), value: currentTime)

                                // 15-minute notches
                                if duration > 0 {
                                    ForEach(1..<Int(duration / 900) + 1, id: \.self) { notchIndex in
                                        let notchTime = Double(notchIndex * 900)
                                        if notchTime <= duration {
                                            Rectangle()
                                                .fill(Color.white.opacity(0.35))
                                                .frame(width: 2, height: 8)
                                                .offset(x: geometry.size.width * CGFloat(notchTime / duration) - 1, y: 0)
                                        }
                                    }
                                }

                                // Slider thumb
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 24, height: 24)
                                    .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 2)
                                    .offset(x: duration > 0 ? geometry.size.width * CGFloat(currentTime / duration) - 12 : -12)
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

                    // Playback controls
                    HStack(spacing: 40) {
                        // Skip backward 15 minutes
                        Button(action: {
                            skipBackward(minutes: 15)
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "gobackward.15")
                                    .font(.title)
                            }
                            .foregroundColor(.white)
                        }

                        // Play/Pause
                        Button(action: {
                            togglePlayPause()
                        }) {
                            Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 64))
                                .foregroundColor(.white)
                        }

                        // Skip forward 15 minutes
                        Button(action: {
                            skipForward(minutes: 15)
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "goforward.15")
                                    .font(.title)
                            }
                            .foregroundColor(.white)
                        }
                    }
                    .padding(.bottom, 20)

                    // Additional skip buttons
                    HStack(spacing: 20) {
                        Button(action: {
                            skipForward(minutes: 30)
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "forward.fill")
                                Text("30m")
                            }
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.2))
                            .cornerRadius(8)
                        }
                    }
                    .padding(.bottom, 40)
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
        }
        .onDisappear {
            stopPlayer()
        }
    }

    // MARK: - Player Setup

    private func setupPlayer() {
        Task {
            // Fetch artwork in background
            if let artworkImage = await SoundCloudService.shared.fetchArtwork(for: track) {
                await MainActor.run {
                    self.artwork = artworkImage
                }
            }

            // Get stream URL
            guard let streamURL = track.streamURL else {
                await MainActor.run {
                    self.errorMessage = "This track is not available for streaming"
                    self.isLoading = false
                }
                return
            }

            // Add client_id to stream URL if needed
            var finalStreamURL = streamURL
            if !streamURL.absoluteString.contains("client_id") {
                // Note: In a real implementation, you would need to add the client_id parameter
                // For now, we'll try the URL as-is
                finalStreamURL = streamURL
            }

            await MainActor.run {
                setupAudioSession()

                let playerItem = AVPlayerItem(url: finalStreamURL)
                self.playerItem = playerItem
                self.player = AVPlayer(playerItem: playerItem)

                // Configure player
                self.player?.automaticallyWaitsToMinimizeStalling = false
                self.player?.allowsExternalPlayback = true
                self.player?.volume = 1.0

                // Setup observers
                setupTimeObserver()
                observePlayerRate()
                setupRemoteCommandCenter()

                // Observe when track ends
                NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: playerItem,
                    queue: .main
                ) { _ in
                    self.playNextTrack()
                }

                // Observe player item status
                NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemNewErrorLogEntry,
                    object: playerItem,
                    queue: .main
                ) { _ in
                    if let error = playerItem.error {
                        self.errorMessage = "Playback error: \(error.localizedDescription)"
                    }
                }

                // Get duration
                let durationSeconds = playerItem.duration.seconds
                if durationSeconds.isFinite && durationSeconds > 0 {
                    self.duration = durationSeconds
                } else {
                    // Use track duration from metadata
                    self.duration = track.durationInSeconds
                }

                // Start playback
                self.player?.play()
                self.isPlaying = true
                self.isLoading = false

                updateNowPlayingInfo()
            }
        }
    }

    private func setupAudioSession() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetooth])
            try audioSession.setActive(true)
        } catch {
            print("Failed to setup audio session: \(error)")
        }
    }

    private func setupTimeObserver() {
        guard let player = player else { return }

        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            guard !self.isDragging && !self.isSeeking else { return }
            self.currentTime = time.seconds

            if let playerItem = self.playerItem, playerItem.duration.isValid && !playerItem.duration.isIndefinite {
                self.duration = playerItem.duration.seconds
            }

            self.isPlaying = player.rate > 0
        }
    }

    private func observePlayerRate() {
        guard let player = player else { return }

        rateObserver = player.observe(\.rate, options: [.new, .initial]) { player, _ in
            DispatchQueue.main.async {
                self.isPlaying = player.rate > 0
                self.updateNowPlayingInfo()
            }
        }
    }

    private func setupRemoteCommandCenter() {
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)

        commandCenter.playCommand.isEnabled = true
        commandCenter.pauseCommand.isEnabled = true
        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.isEnabled = true

        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: 900)] // 15 minutes
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: 900)]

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

        commandCenter.skipForwardCommand.addTarget { _ in
            self.skipForward(minutes: 15)
            return .success
        }

        commandCenter.skipBackwardCommand.addTarget { _ in
            self.skipBackward(minutes: 15)
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let player = player, let playerItem = playerItem else { return }

        var nowPlayingInfo = [String: Any]()

        nowPlayingInfo[MPMediaItemPropertyTitle] = track.title
        if let username = track.username {
            nowPlayingInfo[MPMediaItemPropertyArtist] = username
        }

        let duration = playerItem.duration
        if duration.isValid && !duration.isIndefinite {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration.seconds
        } else {
            nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = track.durationInSeconds
        }

        let currentTime = player.currentTime()
        if currentTime.isValid {
            nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime.seconds
        }

        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = player.rate

        if let artwork = artwork {
            let mediaArtwork = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
            nowPlayingInfo[MPMediaItemPropertyArtwork] = mediaArtwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }

    // MARK: - Playback Controls

    private func togglePlayPause() {
        guard let player = player else { return }

        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    private func seekToTime(_ time: Double) {
        guard let player = player else { return }

        let seekTime = CMTime(seconds: time, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        player.seek(to: seekTime) { completed in
            if completed {
                self.currentTime = time
                self.isDragging = false
                self.isSeeking = false
                self.updateNowPlayingInfo()
            }
        }
    }

    private func skipForward(minutes: Int) {
        guard let player = player else { return }

        let currentTime = player.currentTime()
        let skipInterval = CMTime(seconds: Double(minutes * 60), preferredTimescale: currentTime.timescale)
        var newTime = CMTimeAdd(currentTime, skipInterval)

        if let playerItem = playerItem {
            let duration = playerItem.duration
            if duration.isValid && !duration.isIndefinite {
                let newTimeSeconds = min(newTime.seconds, duration.seconds)
                let snappedSeconds = round(newTimeSeconds / 900) * 900
                let finalTime = min(snappedSeconds, duration.seconds)

                let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))

                isSeeking = true
                withAnimation(.easeOut(duration: 0.3)) {
                    self.currentTime = seekTime.seconds
                }

                player.seek(to: seekTime) { completed in
                    if completed {
                        self.currentTime = seekTime.seconds
                        self.isSeeking = false
                        self.updateNowPlayingInfo()
                    }
                }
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

        let newTimeSeconds = max(newTime.seconds, 0)
        let snappedSeconds = round(newTimeSeconds / 900) * 900
        let finalTime = max(snappedSeconds, 0)

        let seekTime = CMTime(seconds: finalTime, preferredTimescale: CMTimeScale(NSEC_PER_SEC))

        isSeeking = true
        withAnimation(.easeOut(duration: 0.3)) {
            self.currentTime = seekTime.seconds
        }

        player.seek(to: seekTime) { completed in
            if completed {
                self.currentTime = seekTime.seconds
                self.isSeeking = false
                self.updateNowPlayingInfo()
            }
        }
    }

    private func playNextTrack() {
        // Find current track index
        if let currentIndex = allTracks.firstIndex(where: { $0.id == track.id }) {
            let nextIndex = (currentIndex + 1) % allTracks.count
            // Note: We can't change the track here because this is a struct
            // The parent view should handle track navigation
            print("Track ended, next track index would be: \(nextIndex)")
        }
    }

    private func stopPlayer() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)

        if let timeObserver = timeObserver {
            player?.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }

        rateObserver?.invalidate()
        rateObserver = nil

        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.skipForwardCommand.removeTarget(nil)
        commandCenter.skipBackwardCommand.removeTarget(nil)

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - Helpers

    private func formatDuration(_ duration: TimeInterval) -> String {
        let totalSeconds = Int(duration)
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
