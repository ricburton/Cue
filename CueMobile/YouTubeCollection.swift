import Foundation

/// Public video links from the website collection.
enum YouTubeCollection {
    private struct Entry: Decodable {
        var id: String
        var title: String
        var duration: Double

        var video: YouTubeVideo {
            let image = "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg"
            return YouTubeVideo(id: id, title: title, channelTitle: "ricburton.com", description: "",
                                thumbnailURL: image, highResThumbnailURL: image, duration: duration,
                                publishedAt: nil, viewCount: nil, category: nil)
        }
    }

    private static let entries: [Entry] = {
        guard let file = Bundle.main.url(forResource: "YouTubeCollection", withExtension: "json"),
              let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }()
    static let videos = entries.map(\.video)
}
