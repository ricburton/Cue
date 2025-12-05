//
//  YouTubeMixPlayerView.swift
//  Cue
//
//  Full-screen YouTube mix player with controls
//

import SwiftUI
import MediaPlayer
import UIKit
import AVFoundation

struct YouTubeMixPlayerView: View {
    let video: YouTubeVideo
    let allVideos: [YouTubeVideo]
    let onDismiss: () -> Void
    let onVideoChange: ((YouTubeVideo) -> Void)?

    @StateObject private var bookmarkManager = BookmarkManager.shared
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isBookmarked = false
    @State private var longPressedBookmarkId: UUID?
    @State private var thumbnail: UIImage?
    @State private var hideBookmarkControlsOnRestore = false
    @State private var playerError: Int?
    @State private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private var videoIdentifier: String {
        "youtube_\(video.id)"
    }

    private var currentVideoIndex: Int? {
        allVideos.firstIndex(where: { $0.id == video.id })
    }

    private var hasPreviousVideo: Bool {
        guard let index = currentVideoIndex else { return false }
        return index > 0
    }

    private var hasNextVideo: Bool {
        guard let index = currentVideoIndex else { return false }
        return index < allVideos.count - 1
    }

    private func isLandscape(geometry: GeometryProxy) -> Bool {
        geometry.size.width > geometry.size.height
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // Background
                Color.black.ignoresSafeArea()

                // Content - layout based on orientation
                if isLandscape(geometry: geometry) {
                    // LANDSCAPE: Video on left, controls on right
                    HStack(spacing: 0) {
                        // Left: Video player (70%)
                        YouTubePlayerView(
                            videoId: video.id,
                            isPlaying: $isPlaying,
                            currentTime: $currentTime,
                            duration: $duration,
                            onReady: {
                                setupRemoteControls()
                                checkForPlaybackRestore()
                            },
                            onStateChange: { state in
                                updateNowPlayingInfo()
                            },
                            onError: { errorCode in
                                playerError = errorCode
                            }
                        )
                        .frame(width: geometry.size.width * 0.70)

                        // Right: Controls (30%)
                        VStack(spacing: 12) {
                            // Video info
                            VStack(spacing: 4) {
                                Text(video.title)
                                    .font(.caption)
                                    .fontWeight(.semibold)
                                    .foregroundColor(.white)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)

                                Text(video.channelTitle)
                                    .font(.caption2)
                                    .foregroundColor(.white.opacity(0.7))
                                    .lineLimit(1)
                            }
                            .padding(.top, 16)
                            .padding(.horizontal, 8)

                            // Bookmark controls
                            if !hideBookmarkControlsOnRestore {
                                BookmarkControls(
                                    videoIdentifier: videoIdentifier,
                                    currentTime: currentTime,
                                    isBookmarked: isBookmarked,
                                    hasNextBookmark: bookmarkManager.nextBookmark(videoIdentifier: videoIdentifier, afterTimestamp: currentTime) != nil,
                                    hasPreviousBookmark: bookmarkManager.previousBookmark(videoIdentifier: videoIdentifier, beforeTimestamp: currentTime) != nil,
                                    onToggleBookmark: toggleBookmark,
                                    onPreviousBookmark: navigateToPreviousBookmark,
                                    onNextBookmark: navigateToNextBookmark
                                )
                            }

                            // Bookmarks list
                            if !bookmarkManager.bookmarks(for: videoIdentifier).isEmpty {
                                bookmarksList
                                    .frame(maxHeight: 100)
                            }

                            Spacer()

                            // Playback controls
                            AudioPlayerControls(
                                isPlaying: isPlaying,
                                onPlayPause: togglePlayPause,
                                onSkipBackward: skipBackward,
                                onSkipForward: skipForward
                            )
                            .padding(.bottom, 16)
                        }
                        .frame(width: geometry.size.width * 0.30)
                        .background(Color.black.opacity(0.5))
                    }
                } else {
                    // PORTRAIT: Video on top, controls below
                    VStack(spacing: 12) {
                        // Video player (16:9 aspect ratio)
                        YouTubePlayerView(
                            videoId: video.id,
                            isPlaying: $isPlaying,
                            currentTime: $currentTime,
                            duration: $duration,
                            onReady: {
                                setupRemoteControls()
                                checkForPlaybackRestore()
                            },
                            onStateChange: { state in
                                updateNowPlayingInfo()
                            },
                            onError: { errorCode in
                                playerError = errorCode
                            }
                        )
                        .aspectRatio(16/9, contentMode: .fit)
                        .frame(maxWidth: geometry.size.width)

                        // Video info
                        VStack(spacing: 6) {
                            Text(video.title)
                                .font(.headline)
                                .foregroundColor(.white)
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                                .padding(.horizontal, 16)

                            HStack {
                                Text(video.channelTitle)
                                    .font(.subheadline)
                                    .foregroundColor(.white.opacity(0.7))

                                if let viewCount = video.formattedViewCount {
                                    Text("•")
                                        .foregroundColor(.white.opacity(0.5))
                                    Text(viewCount)
                                        .font(.subheadline)
                                        .foregroundColor(.white.opacity(0.7))
                                }
                            }
                        }

                        // Bookmark controls
                        if !hideBookmarkControlsOnRestore {
                            BookmarkControls(
                                videoIdentifier: videoIdentifier,
                                currentTime: currentTime,
                                isBookmarked: isBookmarked,
                                hasNextBookmark: bookmarkManager.nextBookmark(videoIdentifier: videoIdentifier, afterTimestamp: currentTime) != nil,
                                hasPreviousBookmark: bookmarkManager.previousBookmark(videoIdentifier: videoIdentifier, beforeTimestamp: currentTime) != nil,
                                onToggleBookmark: toggleBookmark,
                                onPreviousBookmark: navigateToPreviousBookmark,
                                onNextBookmark: navigateToNextBookmark
                            )
                            .padding(.horizontal, 20)
                        }

                        // Bookmarks list
                        if !bookmarkManager.bookmarks(for: videoIdentifier).isEmpty {
                            bookmarksList
                        }

                        Spacer()

                        // Playback controls
                        AudioPlayerControls(
                            isPlaying: isPlaying,
                            onPlayPause: togglePlayPause,
                            onSkipBackward: skipBackward,
                            onSkipForward: skipForward
                        )
                        .padding(.bottom, 20)
                    }
                }

                // Error overlay
                if let errorCode = playerError {
                    VStack(spacing: 20) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 50))
                            .foregroundColor(.yellow)

                        Text("Video Unavailable")
                            .font(.title2)
                            .fontWeight(.semibold)
                            .foregroundColor(.white)

                        Text(errorMessage(for: errorCode))
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)

                        Button(action: openInYouTube) {
                            HStack {
                                Image(systemName: "play.rectangle.fill")
                                Text("Open in YouTube")
                            }
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(Color.red)
                            .cornerRadius(10)
                        }
                        .padding(.top, 10)

                        Button("Try Another Video") {
                            cleanup()
                            onDismiss()
                        }
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.7))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black.opacity(0.9))
                }
            }
        }
        .statusBar(hidden: true)
        .gesture(
            DragGesture(minimumDistance: 50)
                .onEnded { value in
                    if value.translation.height > 100 {
                        cleanup()
                        onDismiss()
                    }
                }
        )
        .onAppear {
            updateBookmarkState()
            loadThumbnail()
        }
        .onDisappear {
            savePlaybackProgress()
            cleanup()
        }
        .onChange(of: currentTime) { oldValue, newValue in
            updateBookmarkState()

            // Save playback state for restoration
            PlaybackStateManager.shared.saveYouTubePlayback(
                video: video,
                position: newValue,
                isPlaying: isPlaying
            )

            // Auto-save progress every 10 seconds
            if Int(newValue) % 10 == 0 && Int(newValue) != Int(oldValue) {
                savePlaybackProgress()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            PlaybackStateManager.shared.saveImmediately()
            // Start background task to keep audio playing
            if isPlaying {
                backgroundTask = UIApplication.shared.beginBackgroundTask {
                    UIApplication.shared.endBackgroundTask(backgroundTask)
                    backgroundTask = .invalid
                }
                print("YouTube: Started background task for audio playback")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // End background task when returning to foreground
            if backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTask = .invalid
                print("YouTube: Ended background task")
            }
        }
    }

    // MARK: - Bookmarks List

    private var bookmarksList: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(bookmarkManager.bookmarks(for: videoIdentifier)) { bookmark in
                    Button(action: {
                        if longPressedBookmarkId == bookmark.id {
                            withAnimation {
                                longPressedBookmarkId = nil
                            }
                        } else {
                            YouTubePlayerView.seekTo(bookmark.timestamp)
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

    // MARK: - Playback Controls

    private func togglePlayPause() {
        YouTubePlayerView.togglePlayPause()
    }

    private func skipForward(minutes: Int) {
        let newTime = min(currentTime + Double(minutes * 60), duration)
        YouTubePlayerView.seekTo(newTime)
    }

    private func skipBackward(minutes: Int) {
        let newTime = max(currentTime - Double(minutes * 60), 0)
        YouTubePlayerView.seekTo(newTime)
    }

    // MARK: - Bookmarks

    private func updateBookmarkState() {
        isBookmarked = bookmarkManager.hasBookmark(videoIdentifier: videoIdentifier, timestamp: currentTime)
    }

    private func toggleBookmark() {
        if isBookmarked {
            bookmarkManager.removeBookmark(videoIdentifier: videoIdentifier, timestamp: currentTime)
        } else {
            bookmarkManager.addBookmark(videoIdentifier: videoIdentifier, timestamp: currentTime)
        }
        updateBookmarkState()
    }

    private func navigateToPreviousBookmark() {
        guard let bookmark = bookmarkManager.previousBookmark(videoIdentifier: videoIdentifier, beforeTimestamp: currentTime) else { return }
        YouTubePlayerView.seekTo(bookmark.timestamp)
    }

    private func navigateToNextBookmark() {
        guard let bookmark = bookmarkManager.nextBookmark(videoIdentifier: videoIdentifier, afterTimestamp: currentTime) else { return }
        YouTubePlayerView.seekTo(bookmark.timestamp)
    }

    // MARK: - Progress

    private func savePlaybackProgress() {
        bookmarkManager.savePlaybackProgress(videoIdentifier: videoIdentifier, timestamp: currentTime)
    }

    private func checkForPlaybackRestore() {
        // Check for app-level restore
        if let state = PlaybackStateManager.shared.getLastPlaybackState(),
           state.source == .youtube,
           state.identifier == video.id {
            print("YouTube: Restoring playback at \(state.position)s")
            hideBookmarkControlsOnRestore = true

            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                YouTubePlayerView.seekTo(state.position)
                hideBookmarkControlsOnRestore = false
            }
        } else {
            // Check for bookmark-based restore
            let savedProgress = bookmarkManager.getPlaybackProgress(videoIdentifier: videoIdentifier)
            if savedProgress > 5.0 {
                print("YouTube: Restoring to bookmark progress \(Int(savedProgress))s")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    YouTubePlayerView.seekTo(savedProgress)
                }
            }
        }
    }

    // MARK: - Remote Controls

    private func setupRemoteControls() {
        // Ensure audio session is active for background playback
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            print("YouTube: Audio session activated for background playback")
        } catch {
            print("YouTube: Failed to activate audio session: \(error)")
        }

        let commandCenter = MPRemoteCommandCenter.shared()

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

        commandCenter.skipForwardCommand.preferredIntervals = [NSNumber(value: 300), NSNumber(value: 900)]
        commandCenter.skipBackwardCommand.preferredIntervals = [NSNumber(value: 300), NSNumber(value: 900)]

        commandCenter.playCommand.addTarget { _ in
            YouTubePlayerView.play()
            return .success
        }

        commandCenter.pauseCommand.addTarget { _ in
            YouTubePlayerView.pause()
            return .success
        }

        commandCenter.togglePlayPauseCommand.addTarget { _ in
            YouTubePlayerView.togglePlayPause()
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

        // Next/Previous buttons skip 5 minutes (for AirPods double/triple tap, car remote)
        commandCenter.nextTrackCommand.addTarget { _ in
            print("⏭️ AirPods double-tap: Skip forward 5 minutes")
            self.skipForward(minutes: 5)
            self.updateNowPlayingInfo()
            return .success
        }

        commandCenter.previousTrackCommand.addTarget { _ in
            print("⏮️ AirPods triple-tap: Skip backward 5 minutes")
            self.skipBackward(minutes: 5)
            self.updateNowPlayingInfo()
            return .success
        }

        updateNowPlayingInfo()
    }

    private func updateNowPlayingInfo() {
        var nowPlayingInfo = [String: Any]()
        nowPlayingInfo[MPMediaItemPropertyTitle] = video.title
        nowPlayingInfo[MPMediaItemPropertyArtist] = video.channelTitle
        nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
        nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0

        if let thumbnail = thumbnail {
            let artwork = MPMediaItemArtwork(boundsSize: thumbnail.size) { _ in thumbnail }
            nowPlayingInfo[MPMediaItemPropertyArtwork] = artwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    }

    private func loadThumbnail() {
        guard let urlString = video.highResThumbnailURL ?? video.thumbnailURL,
              let url = URL(string: urlString) else { return }

        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                if let image = UIImage(data: data) {
                    await MainActor.run {
                        self.thumbnail = image
                        updateNowPlayingInfo()
                    }
                }
            } catch {
                print("YouTube: Failed to load thumbnail: \(error)")
            }
        }
    }

    private func cleanup() {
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

    private func formatTimestamp(_ timestamp: TimeInterval) -> String {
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

    // MARK: - Error Handling

    private func errorMessage(for code: Int) -> String {
        switch code {
        case 2:
            return "Invalid video ID. The video may have been deleted."
        case 5:
            return "HTML5 player error. Please try again."
        case 100:
            return "This video has been removed or is private."
        case 101, 150, 152:
            return "The video owner doesn't allow embedded playback."
        default:
            return "An error occurred (code \(code)). Try opening in YouTube."
        }
    }

    private func openInYouTube() {
        // Use the video's built-in URLs
        if let appURL = video.youtubeAppURL,
           UIApplication.shared.canOpenURL(appURL) {
            UIApplication.shared.open(appURL)
        } else if let webURL = video.youtubeWebURL {
            UIApplication.shared.open(webURL)
        }
    }
}
