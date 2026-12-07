//
//  MacServerMatching.swift
//  CueMac
//
//  Pure rules for deciding whether a local file is the same mix as a catalog entry.
//  Byte-identical copies are proven with SHA-256 elsewhere; these rules cover the
//  cases hashing can't: iCloud placeholders and different encodes of the same set.
//

import Foundation

nonisolated enum MacServerMatching {
    /// Case, accent, punctuation and extension-insensitive; drops duration tags like "(1hr)".
    static func normalizedTitle(_ raw: String) -> String {
        var title = raw
        let ext = (title as NSString).pathExtension.lowercased()
        if mediaExtensions.contains(ext) { title = (title as NSString).deletingPathExtension }
        title = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .replacingOccurrences(of: "&", with: " and ")
        for pattern in noisePatterns {
            title = title.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        let words = title.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(words).split(separator: " ").joined(separator: " ")
    }

    /// Equal, or one is a truncation of the other (long filenames get cut short).
    static func titlesMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        let (short, long) = lhs.count < rhs.count ? (lhs, rhs) : (rhs, lhs)
        return short.count >= max(20, long.count / 2) && long.hasPrefix(short + " ")
    }

    /// Two encodes of the same file: within 2 s, or 0.1% for very long mixes.
    static func durationsMatch(_ lhs: TimeInterval, _ rhs: TimeInterval) -> Bool {
        guard lhs > 0, rhs > 0 else { return false }
        return abs(lhs - rhs) <= max(2, 0.001 * max(lhs, rhs))
    }

    /// Loose gate before asking Photos for a file to hash; the hash decides.
    static func durationsWorthHashing(_ lhs: TimeInterval, _ rhs: TimeInterval) -> Bool {
        guard lhs > 0, rhs > 0 else { return false }
        return abs(lhs - rhs) <= max(5, 0.005 * max(lhs, rhs))
    }

    /// Titles specific enough to identify a mix with no other evidence (iCloud placeholders
    /// have no readable duration). Short generic names like "Sunset Set" never qualify.
    static func isDistinctive(_ normalized: String) -> Bool {
        normalized.count >= 24 && normalized.split(separator: " ").count >= 4
    }

    private static let mediaExtensions: Set<String> = ["mp4", "m4v", "mov", "mp3", "m4a", "aac", "wav", "flac", "aiff", "mkv", "webm"]

    private static let noisePatterns = [
        // (1hr), [2 hours], (90 min), (1 hour meditation)
        #"[\(\[]\s*\d+(\.\d+)?\s*(h|hr|hrs|hour|hours|min|mins|minute|minutes)\b[^\)\]]*[\)\]]"#,
        // (HQ Version), [4K], (Official Video), (Full Set)
        #"[\(\[]\s*(hq|hd|4k|1080p|720p|official (video|audio)|full (set|show|mix)|audio only)\b[^\)\]]*[\)\]]"#,
    ]
}
