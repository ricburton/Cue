//
//  VideoBookmark.swift
//  Cue
//
//  Bookmark data model and storage
//

import Foundation
import Combine

struct VideoBookmark: Codable, Identifiable, Equatable {
    let id: UUID
    let videoIdentifier: String
    let timestamp: TimeInterval
    let createdAt: Date

    init(videoIdentifier: String, timestamp: TimeInterval) {
        self.id = UUID()
        self.videoIdentifier = videoIdentifier
        self.timestamp = timestamp
        self.createdAt = Date()
    }
}

class BookmarkManager: ObservableObject {
    static let shared = BookmarkManager()

    @Published private(set) var bookmarks: [VideoBookmark] = []
    private let userDefaultsKey = "videoBookmarks"
    private let progressKey = "playbackProgress"

    // Playback progress storage: [videoIdentifier: timestamp]
    private var playbackProgress: [String: TimeInterval] = [:]

    private init() {
        loadBookmarks()
        loadPlaybackProgress()
    }

    // MARK: - Public API

    /// Get all bookmarks for a specific video, sorted by timestamp
    func bookmarks(for videoIdentifier: String) -> [VideoBookmark] {
        return bookmarks
            .filter { $0.videoIdentifier == videoIdentifier }
            .sorted { $0.timestamp < $1.timestamp }
    }

    /// Add a bookmark at the current timestamp
    func addBookmark(videoIdentifier: String, timestamp: TimeInterval) {
        // Round to nearest second to avoid duplicate bookmarks
        let roundedTimestamp = round(timestamp)

        // Check if bookmark already exists at this timestamp (within 1 second)
        let existingBookmark = bookmarks.first {
            $0.videoIdentifier == videoIdentifier &&
            abs($0.timestamp - roundedTimestamp) < 1.0
        }

        if existingBookmark == nil {
            let bookmark = VideoBookmark(videoIdentifier: videoIdentifier, timestamp: roundedTimestamp)
            bookmarks.append(bookmark)
            saveBookmarks()
            print("📌 Bookmark added at \(formatTimestamp(roundedTimestamp))")
        } else {
            print("⚠️ Bookmark already exists at this timestamp")
        }
    }

    /// Remove a specific bookmark
    func removeBookmark(_ bookmark: VideoBookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        saveBookmarks()
        print("🗑️ Bookmark removed at \(formatTimestamp(bookmark.timestamp))")
    }

    /// Remove bookmark at specific timestamp (if exists)
    func removeBookmark(videoIdentifier: String, timestamp: TimeInterval) {
        let roundedTimestamp = round(timestamp)
        bookmarks.removeAll {
            $0.videoIdentifier == videoIdentifier &&
            abs($0.timestamp - roundedTimestamp) < 1.0
        }
        saveBookmarks()
    }

    /// Check if a bookmark exists at the current timestamp
    func hasBookmark(videoIdentifier: String, timestamp: TimeInterval) -> Bool {
        let roundedTimestamp = round(timestamp)
        return bookmarks.contains {
            $0.videoIdentifier == videoIdentifier &&
            abs($0.timestamp - roundedTimestamp) < 1.0
        }
    }

    /// Get the next bookmark after the current timestamp
    func nextBookmark(videoIdentifier: String, afterTimestamp timestamp: TimeInterval) -> VideoBookmark? {
        return bookmarks(for: videoIdentifier)
            .first { $0.timestamp > timestamp + 0.5 } // Add small buffer to avoid same bookmark
    }

    /// Get the previous bookmark before the current timestamp
    func previousBookmark(videoIdentifier: String, beforeTimestamp timestamp: TimeInterval) -> VideoBookmark? {
        return bookmarks(for: videoIdentifier)
            .reversed()
            .first { $0.timestamp < timestamp - 0.5 } // Add small buffer to avoid same bookmark
    }

    /// Remove all bookmarks for a specific video
    func removeAllBookmarks(for videoIdentifier: String) {
        bookmarks.removeAll { $0.videoIdentifier == videoIdentifier }
        saveBookmarks()
    }

    // MARK: - Playback Progress

    /// Save current playback position
    func savePlaybackProgress(videoIdentifier: String, timestamp: TimeInterval) {
        playbackProgress[videoIdentifier] = timestamp
        savePlaybackProgressToDisk()
    }

    /// Get saved playback position (returns 0 if not found)
    func getPlaybackProgress(videoIdentifier: String) -> TimeInterval {
        return playbackProgress[videoIdentifier] ?? 0
    }

    /// Check if there's saved progress for a video
    func hasPlaybackProgress(videoIdentifier: String) -> Bool {
        if let progress = playbackProgress[videoIdentifier] {
            return progress > 5.0 // Only consider it "progress" if more than 5 seconds in
        }
        return false
    }

    // MARK: - Persistence

    private func saveBookmarks() {
        if let encoded = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(encoded, forKey: userDefaultsKey)
        }
    }

    private func loadBookmarks() {
        guard let data = UserDefaults.standard.data(forKey: userDefaultsKey),
              let decoded = try? JSONDecoder().decode([VideoBookmark].self, from: data) else {
            return
        }
        bookmarks = decoded
        print("📚 Loaded \(bookmarks.count) bookmarks")
    }

    private func savePlaybackProgressToDisk() {
        if let encoded = try? JSONEncoder().encode(playbackProgress) {
            UserDefaults.standard.set(encoded, forKey: progressKey)
        }
    }

    private func loadPlaybackProgress() {
        guard let data = UserDefaults.standard.data(forKey: progressKey),
              let decoded = try? JSONDecoder().decode([String: TimeInterval].self, from: data) else {
            return
        }
        playbackProgress = decoded
        print("⏱️ Loaded playback progress for \(playbackProgress.count) tracks")
    }

    // MARK: - Helper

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
