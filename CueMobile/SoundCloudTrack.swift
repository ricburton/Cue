import Foundation

struct SoundCloudTrack: Codable, Identifiable, Equatable {
    let id: Int
    let title: String
    let duration: Double
    let artworkURL: String?
    let permalinkURL: String?
    let user: SoundCloudUser?
    let access: String?
    let playbackCount: Int?
    let userFavorite: Bool?

    var durationInSeconds: Double { duration / 1000 }
    var webURL: URL? {
        guard let permalinkURL, let url = URL(string: permalinkURL),
              url.scheme == "https", ["soundcloud.com", "www.soundcloud.com"].contains(url.host),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    enum CodingKeys: String, CodingKey {
        case id, title, duration, user, access
        case artworkURL = "artwork_url"
        case permalinkURL = "permalink_url"
        case playbackCount = "playback_count"
        case userFavorite = "user_favorite"
    }


}

extension SoundCloudTrack {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enum ResourceKey: String, CodingKey { case urn }
        let resource = try decoder.container(keyedBy: ResourceKey.self)
        if let urn = try resource.decodeIfPresent(String.self, forKey: .urn),
           urn.hasPrefix("soundcloud:tracks:"), let number = Int(urn.dropFirst("soundcloud:tracks:".count)) {
            id = number
        } else if let number = try? values.decode(Int.self, forKey: .id) {
            id = number
        } else {
            let string = try values.decode(String.self, forKey: .id)
            guard let number = Int(string) else {
                throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "Unknown track ID")
            }
            id = number
        }
        title = try values.decode(String.self, forKey: .title)
        duration = try values.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        artworkURL = try values.decodeIfPresent(String.self, forKey: .artworkURL)
        permalinkURL = try values.decodeIfPresent(String.self, forKey: .permalinkURL)
        user = try values.decodeIfPresent(SoundCloudUser.self, forKey: .user)
        access = try values.decodeIfPresent(String.self, forKey: .access)
        playbackCount = try values.decodeIfPresent(Int.self, forKey: .playbackCount)
        userFavorite = try values.decodeIfPresent(Bool.self, forKey: .userFavorite)
    }
}

struct SoundCloudUser: Codable, Equatable {
    let username: String
    let avatarURL: String?
    enum CodingKeys: String, CodingKey {
        case username
        case avatarURL = "avatar_url"
    }
}

// A removed track or playlist placeholder can occur alongside valid items on any API page.
struct SoundCloudEntries<Item: Decodable>: Decodable {
    let items: [Item]
    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var available: [Item] = []
        while !container.isAtEnd {
            let entry = try container.superDecoder()
            if let item = try? Item(from: entry) { available.append(item) }
        }
        items = available
    }
}

enum SoundCloudCollection {
    static let bundled: [SoundCloudTrack] = {
        guard let url = Bundle.main.url(forResource: "SoundCloudCollection", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode(SoundCloudEntries<SoundCloudTrack>.self, from: data) else { return [] }
        return entries.items.filter { $0.webURL != nil }
    }()

    // The public website keeps a separate copy of the collection, in its original export format.
    static func fromWebsite() async throws -> [SoundCloudTrack] {
        var request = URLRequest(url: URL(string: "https://ricburton.com/music-data.json")!)
        request.timeoutInterval = 12
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SoundCloudError.invalidResponse }
        struct Export: Decodable { let tracks: SoundCloudEntries<WebsiteTrack> }
        struct WebsiteTrack: Decodable {
            let id: Int
            let title: String
            let permalink: String
            let artist: String?
            let art: String?
            let dur: Double?
            let plays: Int?
        }
        let entries = try JSONDecoder().decode(Export.self, from: data)
        var seen = Set<Int>()
        let tracks = entries.tracks.items.map {
            SoundCloudTrack(id: $0.id, title: $0.title, duration: $0.dur ?? 0, artworkURL: $0.art,
                            permalinkURL: $0.permalink, user: $0.artist.map { SoundCloudUser(username: $0, avatarURL: nil) },
                            access: nil, playbackCount: $0.plays, userFavorite: nil)
        }.filter { $0.webURL != nil && seen.insert($0.id).inserted }
        guard !tracks.isEmpty else { throw SoundCloudError.invalidResponse }
        return tracks
    }
}
