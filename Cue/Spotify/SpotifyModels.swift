import Foundation

struct SpotifyImage: Decodable { let url: URL }
struct SpotifyArtist: Decodable { let name: String }
struct SpotifyAlbum: Decodable { let name: String; let images: [SpotifyImage] }
struct SpotifyTrack: Decodable, Identifiable {
    let id: String?
    let uri: String
    let name: String
    let artists: [SpotifyArtist]
    let album: SpotifyAlbum?
    let external_urls: [String: URL]?
    let is_playable: Bool?
    var subtitle: String { artists.map(\.name).joined(separator: ", ") }
    var link: URL? { external_urls?["spotify"] }
}
struct SpotifyPlaylist: Decodable, Identifiable {
    let id: String
    let uri: String
    let name: String
    let images: [SpotifyImage]?
    let external_urls: [String: URL]?
}
struct SpotifyPage<T: Decodable>: Decodable {
    let items: [T]
    let next: URL?
}
struct SpotifySavedTrack: Decodable { let track: SpotifyTrack }
struct SpotifyPlaylistEntry: Decodable {
    let item: SpotifyTrack?
    enum CodingKeys: String, CodingKey { case item, track }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        item = (try? values.decodeIfPresent(SpotifyTrack.self, forKey: .item))
            ?? (try? values.decodeIfPresent(SpotifyTrack.self, forKey: .track))
    }
}
struct SpotifySearch: Decodable { let tracks: SpotifyPage<SpotifyTrack>? }
struct SpotifyProfile: Decodable { let display_name: String? }
struct SpotifyDevice: Decodable, Identifiable {
    let id: String?
    let name: String
    let is_active: Bool
    let is_restricted: Bool
}
struct SpotifyDevices: Decodable { let devices: [SpotifyDevice] }
struct SpotifyPlayback: Decodable {
    let is_playing: Bool
    let item: SpotifyTrack?
    let device: SpotifyDevice?
}
struct SpotifyTokenResponse: Decodable {
    let access_token: String
    let refresh_token: String?
    let expires_in: Double
    let scope: String?
}
struct SpotifyCredentials: Codable {
    let clientID: String
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
    var scopes: String? = nil
    var permitsInAppPlayback: Bool {
        Set((scopes ?? "").split(separator: " ").map(String.init))
            .isSuperset(of: ["streaming", "user-read-email", "user-read-private"])
    }
}

struct SpotifyLocalPlaybackState: Decodable {
    let paused: Bool
    let position: Double
    let duration: Double
    let track_window: TrackWindow
    struct TrackWindow: Decodable {
        let current_track: SpotifyTrack
        let next_tracks: [SpotifyTrack]
    }
}

enum SpotifyFailure: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}
