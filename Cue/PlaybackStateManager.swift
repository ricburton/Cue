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
}

struct PlaybackState: Codable {
    let source: PlaybackSource
    let identifier: String // Video asset ID or SoundCloud track ID
    let position: Double // Playback position in seconds
    let timestamp: Date // When this state was saved

    // Additional metadata for restoration
    let videoURL: String? // For videos
    let soundcloudTrackData: Data? // Encoded SoundCloudTrack
}

class PlaybackStateManager {
    static let shared = PlaybackStateManager()

    private let userDefaults = UserDefaults.standard
    private let stateKey = "lastPlaybackState"
    private let autoSaveInterval: TimeInterval = 5.0 // Save every 5 seconds

    private var autoSaveTimer: Timer?
    private var pendingState: PlaybackState?

    private init() {
        startAutoSave()
    }

    // MARK: - Save State

    func saveVideoPlayback(assetIdentifier: String, position: Double, videoURL: String? = nil) {
        let state = PlaybackState(
            source: .video,
            identifier: assetIdentifier,
            position: position,
            timestamp: Date(),
            videoURL: videoURL,
            soundcloudTrackData: nil
        )
        pendingState = state
        print("📍 Pending video state save: \(assetIdentifier) at \(formatTime(position))")
    }

    func saveSoundCloudPlayback(track: SoundCloudTrack, position: Double) {
        // Encode the track for restoration
        let trackData = try? JSONEncoder().encode(track)

        let state = PlaybackState(
            source: .soundcloud,
            identifier: String(track.id),
            position: position,
            timestamp: Date(),
            videoURL: nil,
            soundcloudTrackData: trackData
        )
        pendingState = state
        print("📍 Pending SoundCloud state save: \(track.title) at \(formatTime(position))")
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

        print("✅ Found recent playback state: \(state.source.rawValue) - \(state.identifier) at \(formatTime(state.position))")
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
