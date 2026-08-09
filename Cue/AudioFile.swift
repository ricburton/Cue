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

    // Computed property to resolve URL from bookmark
    var fileURL: URL? {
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

    // Decoded artwork is cached: this property is hit on every grid cell render,
    // and UIImage(data:) decodes the full image each call, which stutters scrolling
    private static let artworkCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 100
        return cache
    }()

    // Computed property for artwork UIImage
    var artwork: UIImage? {
        guard let data = artworkData else { return nil }
        let key = id as NSString
        if let cached = Self.artworkCache.object(forKey: key) {
            return cached
        }
        guard let image = UIImage(data: data) else { return nil }
        Self.artworkCache.setObject(image, forKey: key)
        return image
    }

    // Formatted duration string
    var formattedDuration: String {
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
        sourceType: AudioSourceType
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
            id: UUID().uuidString,
            title: title,
            artist: artist,
            duration: duration,
            fileBookmarkData: bookmarkData,
            sourceType: sourceType,
            importedAt: Date(),
            artworkData: artworkData
        )
    }
}

// MARK: - Minimum Duration Constant
extension AudioFile {
    static let minimumDurationForImport: TimeInterval = 3600 // 1 hour
}
