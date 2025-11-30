//
//  YouTubeVideo.swift
//  Cue
//
//  Data models for YouTube videos and mix categories
//

import Foundation

// MARK: - Mix Categories

enum YouTubeMixCategory: String, CaseIterable, Identifiable, Codable {
    case popularThisMonth = "This Month"
    case popularThisYear = "This Year"
    case popularAllTime = "All Time"
    case cercle = "Cercle"
    case boilerRoom = "Boiler Room"
    case burningMan = "Burning Man"
    case melodicHouse = "Melodic House"
    case techno = "Techno"

    var id: String { rawValue }

    var searchQuery: String {
        switch self {
        case .popularThisMonth, .popularThisYear, .popularAllTime:
            return "DJ set live full performance"
        case .cercle:
            return "Cercle live set full"
        case .boilerRoom:
            return "Boiler Room DJ set full"
        case .burningMan:
            return "Burning Man DJ set sunrise"
        case .melodicHouse:
            return "melodic house mix full set 2024"
        case .techno:
            return "techno DJ set full warehouse"
        }
    }

    var icon: String {
        switch self {
        case .popularThisMonth:
            return "calendar"
        case .popularThisYear:
            return "star.fill"
        case .popularAllTime:
            return "crown.fill"
        case .cercle:
            return "mountain.2.fill"
        case .boilerRoom:
            return "flame.fill"
        case .burningMan:
            return "sun.max.fill"
        case .melodicHouse:
            return "waveform"
        case .techno:
            return "bolt.fill"
        }
    }

    var color: String {
        switch self {
        case .popularThisMonth:
            return "5DADE2" // Light blue
        case .popularThisYear:
            return "FFD700" // Gold
        case .popularAllTime:
            return "9B59B6" // Purple/crown
        case .cercle:
            return "4ECDC4" // Teal
        case .boilerRoom:
            return "FF6B6B" // Red
        case .burningMan:
            return "F7B731" // Orange/Gold
        case .melodicHouse:
            return "A55EEA" // Purple
        case .techno:
            return "2D3436" // Dark gray
        }
    }

    // Minimum view count filter - scales with time window
    var minimumViewCount: Int? {
        switch self {
        case .popularThisMonth:
            return 10_000      // 10k+ for recent uploads
        case .popularThisYear:
            return 100_000     // 100k+ for this year
        case .popularAllTime:
            return 500_000     // 500k+ for classics
        default:
            return nil
        }
    }

    // Date filter - how far back to search
    var publishedAfterDate: Date? {
        let calendar = Calendar.current
        let now = Date()

        switch self {
        case .popularThisMonth:
            return calendar.date(byAdding: .day, value: -30, to: now)
        case .popularThisYear:
            return calendar.date(byAdding: .year, value: -1, to: now)
        case .popularAllTime:
            return nil  // No date filter
        default:
            return nil
        }
    }
}

// MARK: - YouTube Video Model

struct YouTubeVideo: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let channelTitle: String
    let description: String
    let thumbnailURL: String?
    let highResThumbnailURL: String?
    let duration: TimeInterval // Duration in seconds
    let publishedAt: Date?
    let viewCount: Int?
    let category: YouTubeMixCategory?

    var durationInSeconds: TimeInterval { duration }

    var formattedDuration: String {
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        } else {
            return "\(minutes)m"
        }
    }

    var formattedViewCount: String? {
        guard let count = viewCount else { return nil }
        if count >= 1_000_000 {
            return String(format: "%.1fM views", Double(count) / 1_000_000)
        } else if count >= 1_000 {
            return String(format: "%.1fK views", Double(count) / 1_000)
        } else {
            return "\(count) views"
        }
    }

    // For opening in YouTube app
    var youtubeAppURL: URL? {
        URL(string: "youtube://watch?v=\(id)")
    }

    var youtubeWebURL: URL? {
        URL(string: "https://www.youtube.com/watch?v=\(id)")
    }
}

// MARK: - YouTube API Response Models

struct YouTubeSearchResponse: Codable {
    let items: [YouTubeSearchItem]
    let nextPageToken: String?
    let pageInfo: YouTubePageInfo?
}

struct YouTubeSearchItem: Codable {
    let id: YouTubeVideoID
    let snippet: YouTubeSnippet

    struct YouTubeVideoID: Codable {
        let videoId: String?
    }
}

struct YouTubeSnippet: Codable {
    let title: String
    let description: String
    let channelTitle: String
    let publishedAt: String?
    let thumbnails: YouTubeThumbnails?
}

struct YouTubeThumbnails: Codable {
    let medium: YouTubeThumbnail?
    let high: YouTubeThumbnail?
    let maxres: YouTubeThumbnail?
}

struct YouTubeThumbnail: Codable {
    let url: String
    let width: Int?
    let height: Int?
}

struct YouTubePageInfo: Codable {
    let totalResults: Int?
    let resultsPerPage: Int?
}

// MARK: - Video Details Response (for duration)

struct YouTubeVideoDetailsResponse: Codable {
    let items: [YouTubeVideoDetail]
}

struct YouTubeVideoDetail: Codable {
    let id: String
    let contentDetails: YouTubeContentDetails?
    let statistics: YouTubeStatistics?
}

struct YouTubeContentDetails: Codable {
    let duration: String // ISO 8601 duration format: PT1H30M45S
}

struct YouTubeStatistics: Codable {
    let viewCount: String?
    let likeCount: String?
}

// MARK: - Duration Parsing

extension String {
    /// Parses ISO 8601 duration format (PT1H30M45S) to seconds
    func parseISO8601Duration() -> TimeInterval {
        var duration: TimeInterval = 0

        let pattern = "PT(?:(\\d+)H)?(?:(\\d+)M)?(?:(\\d+)S)?"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
              let match = regex.firstMatch(in: self, options: [], range: NSRange(startIndex..., in: self)) else {
            return 0
        }

        if let hoursRange = Range(match.range(at: 1), in: self), let hours = Int(self[hoursRange]) {
            duration += TimeInterval(hours * 3600)
        }
        if let minutesRange = Range(match.range(at: 2), in: self), let minutes = Int(self[minutesRange]) {
            duration += TimeInterval(minutes * 60)
        }
        if let secondsRange = Range(match.range(at: 3), in: self), let seconds = Int(self[secondsRange]) {
            duration += TimeInterval(seconds)
        }

        return duration
    }

    /// Decodes HTML entities in a string (e.g., &quot; -> ", &amp; -> &)
    func decodingHTMLEntities() -> String {
        var result = self

        // Common HTML entities
        let entities: [(String, String)] = [
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'"),
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&nbsp;", " "),
            ("&#x27;", "'"),
            ("&#x22;", "\""),
            ("&ndash;", "\u{2013}"),  // en-dash
            ("&mdash;", "\u{2014}"),  // em-dash
            ("&lsquo;", "\u{2018}"),  // left single quote
            ("&rsquo;", "\u{2019}"),  // right single quote
            ("&ldquo;", "\u{201C}"),  // left double quote
            ("&rdquo;", "\u{201D}"),  // right double quote
            ("&hellip;", "\u{2026}")  // ellipsis
        ]

        for (entity, replacement) in entities {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }

        // Handle numeric entities like &#123;
        let numericPattern = "&#(\\d+);"
        if let regex = try? NSRegularExpression(pattern: numericPattern, options: []) {
            let range = NSRange(result.startIndex..., in: result)
            let matches = regex.matches(in: result, options: [], range: range).reversed()

            for match in matches {
                if let codeRange = Range(match.range(at: 1), in: result),
                   let code = Int(result[codeRange]),
                   let scalar = Unicode.Scalar(code) {
                    let char = String(Character(scalar))
                    if let fullRange = Range(match.range, in: result) {
                        result.replaceSubrange(fullRange, with: char)
                    }
                }
            }
        }

        return result
    }
}
