//
//  AudioFile.swift
//  Cue
//
//  Model for imported audio files (long-form mixes)
//

import Foundation
import UIKit

enum AudioSourceType: String, Codable {
    case local      // On-device storage
    case files      // Files app (includes iCloud)
    case dropbox    // Dropbox via Files app
    case googleDrive // Google Drive via Files app
}

struct AudioFile: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let artist: String?
    let duration: TimeInterval
    let fileBookmarkData: Data  // Security-scoped bookmark for file access
    let sourceType: AudioSourceType
    let importedAt: Date
    var artworkData: Data?

    var managedFilename: String?
    var contentDigest: String?

    static var directory: URL {
        URL.documentsDirectory.appendingPathComponent("ImportedAudio", isDirectory: true)
    }

    // Resolve managed imports relative to the current sandbox after upgrades or restores.
    var fileURL: URL? {
        if let managedFilename, URL(fileURLWithPath: managedFilename).lastPathComponent == managedFilename {
            return Self.directory.appendingPathComponent(managedFilename)
        }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: fileBookmarkData,
            options: .withoutUI,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        return url
    }

    // Computed property for artwork UIImage
    var artwork: UIImage? {
        guard let data = artworkData else { return nil }
        return UIImage(data: data)
    }

    // Formatted duration string
    var formattedDuration: String {
        guard duration.isFinite, duration >= 0 else { return "—" }
        if duration < 60 { return "\(Int(duration))s" }
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else {
            return "\(minutes)m"
        }
    }

    // Duration in hours for filtering
    var durationInHours: Double {
        duration / 3600.0
    }

    // Check if file is still accessible
    var isAccessible: Bool {
        guard let url = fileURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    // Equatable - compare by ID only
    static func == (lhs: AudioFile, rhs: AudioFile) -> Bool {
        lhs.id == rhs.id
    }

    // Create from URL with metadata extraction
    static func create(
        from url: URL,
        title: String,
        artist: String?,
        duration: TimeInterval,
        artworkData: Data?,
        sourceType: AudioSourceType,
        id: String = UUID().uuidString,
        importedAt: Date = Date()
    ) -> AudioFile? {
        // Create security-scoped bookmark
        guard let bookmarkData = try? url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else {
            print("AudioFile: Failed to create bookmark for \(url.lastPathComponent)")
            return nil
        }

        return AudioFile(
            id: id,
            title: title,
            artist: artist,
            duration: duration,
            fileBookmarkData: bookmarkData,
            sourceType: sourceType,
            importedAt: importedAt,
            artworkData: artworkData
        )
    }
}
