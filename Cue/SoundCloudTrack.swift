//
//  SoundCloudTrack.swift
//  Cue
//
//  SoundCloud track data model
//

import Foundation

struct SoundCloudTrack: Identifiable, Codable, Equatable {
    let id: Int
    let title: String
    let durationInSeconds: TimeInterval
    let playbackCount: Int?
    let artworkURL: URL?
    let streamURL: URL?
    let permalinkURL: URL?
    let username: String?
    let description: String?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case durationInSeconds = "duration"
        case playbackCount = "playback_count"
        case artworkURL = "artwork_url"
        case streamURL = "stream_url"
        case permalinkURL = "permalink_url"
        case username = "user"
        case description
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)

        // Duration is in milliseconds from API, convert to seconds
        let durationMs = try container.decode(Int.self, forKey: .durationInSeconds)
        durationInSeconds = TimeInterval(durationMs) / 1000.0

        playbackCount = try? container.decode(Int.self, forKey: .playbackCount)

        // Handle artwork URL
        if let artworkURLString = try? container.decode(String.self, forKey: .artworkURL) {
            // SoundCloud returns artwork URLs with "-large", replace with "-t500x500" for better quality
            let highResURL = artworkURLString.replacingOccurrences(of: "-large", with: "-t500x500")
            artworkURL = URL(string: highResURL)
        } else {
            artworkURL = nil
        }

        if let streamURLString = try? container.decode(String.self, forKey: .streamURL) {
            streamURL = URL(string: streamURLString)
        } else {
            streamURL = nil
        }

        if let permalinkURLString = try? container.decode(String.self, forKey: .permalinkURL) {
            permalinkURL = URL(string: permalinkURLString)
        } else {
            permalinkURL = nil
        }

        // Extract username from user object
        if let userDict = try? container.decode([String: String].self, forKey: .username) {
            username = userDict["username"]
        } else {
            username = nil
        }

        description = try? container.decode(String.self, forKey: .description)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(Int(durationInSeconds * 1000), forKey: .durationInSeconds)
        try container.encodeIfPresent(playbackCount, forKey: .playbackCount)
        try container.encodeIfPresent(artworkURL?.absoluteString, forKey: .artworkURL)
        try container.encodeIfPresent(streamURL?.absoluteString, forKey: .streamURL)
        try container.encodeIfPresent(permalinkURL?.absoluteString, forKey: .permalinkURL)
        try container.encodeIfPresent(description, forKey: .description)
    }

    // For testing
    init(id: Int, title: String, durationInSeconds: TimeInterval, playbackCount: Int? = nil, artworkURL: URL? = nil, streamURL: URL? = nil, permalinkURL: URL? = nil, username: String? = nil, description: String? = nil) {
        self.id = id
        self.title = title
        self.durationInSeconds = durationInSeconds
        self.playbackCount = playbackCount
        self.artworkURL = artworkURL
        self.streamURL = streamURL
        self.permalinkURL = permalinkURL
        self.username = username
        self.description = description
    }
}

enum SoundCloudError: Error, Equatable {
    case notAuthenticated
    case invalidResponse
    case networkError(String)
    case authenticationFailed
    case missingClientCredentials
    case requestCancelled
    case noStreamableURL

    var localizedDescription: String {
        switch self {
        case .notAuthenticated:
            return "Please connect your SoundCloud account"
        case .invalidResponse:
            return "Invalid response from SoundCloud"
        case .networkError(let message):
            return "Network error: \(message)"
        case .authenticationFailed:
            return "Authentication failed. Please try again."
        case .missingClientCredentials:
            return "SoundCloud API credentials not configured. Please contact support."
        case .requestCancelled:
            return "Request was cancelled"
        case .noStreamableURL:
            return "This track is not available for streaming"
        }
    }
}
