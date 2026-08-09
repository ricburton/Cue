//
//  PlaybackStateManager.swift
//  Cue
//
//  Manages persistent playback state across app launches
//

import Foundation

enum PlaybackSource: String, Codable {
    case video
    case soundcloud
    case youtube
    case audioFile
}

struct PlaybackState: Codable {
    let source: PlaybackSource
    let identifier: String // Video asset ID, SoundCloud track ID, or YouTube video ID
    let position: Double // Playback position in seconds
    let timestamp: Date // When this state was saved
    let wasPlaying: Bool // Whether playback was active when saved

    // Additional metadata for restoration
    let videoURL: String? // For videos
    let soundcloudTrackData: Data? // Encoded SoundCloudTrack
    let youtubeVideoData: Data? // Encoded YouTubeVideo
    let audioFileData: Data? // Encoded AudioFile

    // For backwards compatibility with existing saved states
    init(source: PlaybackSource, identifier: String, position: Double, timestamp: Date, wasPlaying: Bool, videoURL: String?, soundcloudTrackData: Data?, youtubeVideoData: Data? = nil, audioFileData: Data? = nil) {
        self.source = source
        self.identifier = identifier
        self.position = position
        self.timestamp = timestamp
        self.wasPlaying = wasPlaying
        self.videoURL = videoURL
        self.soundcloudTrackData = soundcloudTrackData
        self.youtubeVideoData = youtubeVideoData
        self.audioFileData = audioFileData
    }
}

class PlaybackStateManager {
    static let shared = PlaybackStateManager()

    private let userDefaults = UserDefaults.standard
    private let stateKey = "lastPlaybackState"
    private let autoSaveInterval: TimeInterval = 5.0 // Save every 5 seconds

    private var autoSaveTimer: Timer?
    private var pendingState: PlaybackState?

    // These save methods are called from periodic time observers (several times
    // a second). Encoding the payload (which can include full artwork data) on
    // every tick is wasteful - the payload only changes when the item changes,
    // so cache the encoded data per identifier.
    private var encodedPayloadKey: String?
    private var encodedPayloadData: Data?

    private func cachedEncode<T: Encodable>(_ value: T, key: String) -> Data? {
        if encodedPayloadKey == key {
            return encodedPayloadData
        }
        let data = try? JSONEncoder().encode(value)
        encodedPayloadKey = key
        encodedPayloadData = data
        return data
    }

    private init() {
        startAutoSave()
    }

    // MARK: - Save State

    func saveVideoPlayback(assetIdentifier: String, position: Double, isPlaying: Bool, videoURL: String? = nil) {
        let state = PlaybackState(
            source: .video,
            identifier: assetIdentifier,
            position: position,
            timestamp: Date(),
            wasPlaying: isPlaying,
            videoURL: videoURL,
            soundcloudTrackData: nil,
            youtubeVideoData: nil
        )
        pendingState = state
    }

    func saveSoundCloudPlayback(track: SoundCloudTrack, position: Double, isPlaying: Bool) {
        // Encode the track for restoration
        let trackData = cachedEncode(track, key: "soundcloud_\(track.id)")

        let state = PlaybackState(
            source: .soundcloud,
            identifier: String(track.id),
            position: position,
            timestamp: Date(),
            wasPlaying: isPlaying,
            videoURL: nil,
            soundcloudTrackData: trackData,
            youtubeVideoData: nil
        )
        pendingState = state
    }

    func saveYouTubePlayback(video: YouTubeVideo, position: Double, isPlaying: Bool) {
        // Encode the video for restoration
        let videoData = cachedEncode(video, key: "youtube_\(video.id)")

        let state = PlaybackState(
            source: .youtube,
            identifier: video.id,
            position: position,
            timestamp: Date(),
            wasPlaying: isPlaying,
            videoURL: nil,
            soundcloudTrackData: nil,
            youtubeVideoData: videoData
        )
        pendingState = state
    }

    func saveAudioFilePlayback(file: AudioFile, position: Double, isPlaying: Bool) {
        // Encode the audio file for restoration (can include large artwork data,
        // so the cached encode matters here)
        let fileData = cachedEncode(file, key: "audiofile_\(file.id)")

        let state = PlaybackState(
            source: .audioFile,
            identifier: file.id,
            position: position,
            timestamp: Date(),
            wasPlaying: isPlaying,
            videoURL: nil,
            soundcloudTrackData: nil,
            youtubeVideoData: nil,
            audioFileData: fileData
        )
        pendingState = state
    }

    func getYouTubeVideo(from state: PlaybackState) -> YouTubeVideo? {
        guard state.source == .youtube,
              let videoData = state.youtubeVideoData,
              let video = try? JSONDecoder().decode(YouTubeVideo.self, from: videoData) else {
            return nil
        }
        return video
    }

    func getAudioFile(from state: PlaybackState) -> AudioFile? {
        guard state.source == .audioFile,
              let fileData = state.audioFileData,
              let file = try? JSONDecoder().decode(AudioFile.self, from: fileData) else {
            return nil
        }
        return file
    }

    func clearState() {
        pendingState = nil
        userDefaults.removeObject(forKey: stateKey)
        print("🗑️ Cleared playback state")
    }

    // MARK: - Restore State

    func getLastPlaybackState() -> PlaybackState? {
        guard let data = userDefaults.data(forKey: stateKey),
              let state = try? JSONDecoder().decode(PlaybackState.self, from: data) else {
            return nil
        }

        // Only restore recent states (within last 24 hours)
        let hoursSinceLastPlay = Date().timeIntervalSince(state.timestamp) / 3600
        guard hoursSinceLastPlay < 24 else {
            print("⏰ Playback state too old (\(Int(hoursSinceLastPlay))h), ignoring")
            return nil
        }

        // Only restore if it was actively playing when the app was backgrounded/killed
        // Don't restore if the user manually paused or dismissed
        guard state.wasPlaying else {
            print("⏸️ Playback state found but was paused/dismissed, not restoring")
            return nil
        }

        print("✅ Found recent playback state: \(state.source.rawValue) - \(state.identifier) at \(formatTime(state.position)) - was playing")
        return state
    }

    func getSoundCloudTrack(from state: PlaybackState) -> SoundCloudTrack? {
        guard state.source == .soundcloud,
              let trackData = state.soundcloudTrackData,
              let track = try? JSONDecoder().decode(SoundCloudTrack.self, from: trackData) else {
            return nil
        }
        return track
    }

    // MARK: - Auto-save

    private func startAutoSave() {
        autoSaveTimer = Timer.scheduledTimer(withTimeInterval: autoSaveInterval, repeats: true) { [weak self] _ in
            self?.flushPendingState()
        }
    }

    private func flushPendingState() {
        guard let state = pendingState else { return }

        if let encoded = try? JSONEncoder().encode(state) {
            userDefaults.set(encoded, forKey: stateKey)
            print("💾 Saved playback state: \(state.source.rawValue) - \(state.identifier) at \(formatTime(state.position))")
        }
    }

    func saveImmediately() {
        flushPendingState()
    }

    // MARK: - Helpers

    private func formatTime(_ seconds: Double) -> String {
        let hours = Int(seconds) / 3600
        let minutes = (Int(seconds) % 3600) / 60
        let secs = Int(seconds) % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%d:%02d", minutes, secs)
        }
    }

    deinit {
        autoSaveTimer?.invalidate()
        flushPendingState()
    }
}
