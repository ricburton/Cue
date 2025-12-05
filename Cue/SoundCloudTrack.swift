//
//  SoundCloudTrack.swift
//  Cue
//
//  SoundCloud track data model
//

import Foundation
import UIKit

// Response wrapper for /me/likes/tracks endpoint
struct SoundCloudLikesResponse: Codable {
    let collection: [SoundCloudLike]
    let nextHref: String?

    enum CodingKeys: String, CodingKey {
        case collection
        case nextHref = "next_href"
    }
}

struct SoundCloudLike: Codable {
    let createdAt: String
    let track: SoundCloudTrack?

    enum CodingKeys: String, CodingKey {
        case createdAt = "created_at"
        case track
    }
}

struct SoundCloudTrack: Codable, Identifiable, Equatable {
    let id: Int
    let title: String
    let duration: TimeInterval // in milliseconds from API
    let artworkURL: String?
    let streamURL: String?
    let permalinkURL: String?
    let user: SoundCloudUser?
    let access: String? // playable, preview, or blocked
    let playbackCount: Int? // number of times streamed

    var artworkImage: UIImage?

    enum CodingKeys: String, CodingKey {
        case id, title, duration
        case artworkURL = "artwork_url"
        case streamURL = "stream_url"
        case permalinkURL = "permalink_url"
        case user, access
        case playbackCount = "playback_count"
    }

    // Custom decoder to handle missing/null fields gracefully
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        id = try container.decode(Int.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        artworkURL = try? container.decode(String.self, forKey: .artworkURL)
        streamURL = try? container.decode(String.self, forKey: .streamURL)
        permalinkURL = try? container.decode(String.self, forKey: .permalinkURL)
        user = try? container.decode(SoundCloudUser.self, forKey: .user)
        access = try? container.decode(String.self, forKey: .access)
        playbackCount = try? container.decode(Int.self, forKey: .playbackCount)
    }

    // Helper to check if track is streamable
    var isStreamable: Bool {
        return access == "playable" || access == "preview"
    }

    // Convert duration from milliseconds to seconds
    var durationInSeconds: TimeInterval {
        return duration / 1000.0
    }

    // Equatable conformance - compare by ID
    static func == (lhs: SoundCloudTrack, rhs: SoundCloudTrack) -> Bool {
        return lhs.id == rhs.id
    }
}

struct SoundCloudUser: Codable {
    let id: Int
    let username: String
    let avatarURL: String?
    
    enum CodingKeys: String, CodingKey {
        case id, username
        case avatarURL = "avatar_url"
    }
}

struct SoundCloudPlaylist: Codable, Identifiable {
    let id: Int
    let title: String
    let duration: TimeInterval
    let artworkURL: String?
    let tracks: [SoundCloudTrack]?
    let trackCount: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, duration
        case artworkURL = "artwork_url"
        case tracks
        case trackCount = "track_count"
    }

    var durationInSeconds: TimeInterval {
        return duration / 1000.0
    }
}