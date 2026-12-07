import Foundation
import MediaPlayer

enum NowPlayingMetadata {
    static var appTitle: String {
        if let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
           !displayName.isEmpty {
            return displayName
        }

        if let bundleName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
           !bundleName.isEmpty {
            return bundleName
        }

        return "Cue"
    }

    /// Lock screen / Control Center: the mix is the title and the artist the subtitle, with
    /// the app as the album line (so it's still clear which app is playing).
    /// `moment`: the named moment playing now, shown first on the subtitle line.
    static func info(title: String, artist: String?, moment: String? = nil) -> [String: Any] {
        var info: [String: Any] = [:]
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        info[MPMediaItemPropertyTitle] = trimmed.isEmpty ? appTitle : trimmed
        if let artist = artist?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty {
            info[MPMediaItemPropertyArtist] = artist
        }
        if let moment, !moment.isEmpty {
            info[MPMediaItemPropertyArtist] = [moment, info[MPMediaItemPropertyArtist] as? String].compactMap { $0 }.joined(separator: " · ")
        }
        info[MPMediaItemPropertyAlbumTitle] = appTitle
        return info
    }
}
