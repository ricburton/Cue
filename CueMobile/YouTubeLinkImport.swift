import Foundation
import SwiftUI

enum YouTubeLink {
    static func videoID(from text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = value.contains("://") ? value : "https://" + value
        guard let url = URLComponents(string: address),
              ["https", "http"].contains(url.scheme?.lowercased()),
              url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/")
        let id: String?
        switch host {
        case "youtu.be", "www.youtu.be":
            id = parts.count == 1 ? String(parts[0]) : nil
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "www.youtube-nocookie.com":
            if url.path == "/watch" {
                id = url.queryItems?.first(where: { $0.name == "v" })?.value
            } else if parts.count == 2, ["shorts", "embed", "live"].contains(parts[0]) {
                id = String(parts[1])
            } else { return nil }
        default: return nil
        }
        guard let id, id.utf8.count == 11,
              id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else { return nil }
        return id
    }

    static func video(id: String, title: String? = nil, author: String? = nil) -> YouTubeVideo {
        let thumbnail = "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg"
        return YouTubeVideo(id: id, title: title ?? "YouTube video " + id, channelTitle: author ?? "YouTube",
                            description: "", thumbnailURL: thumbnail, highResThumbnailURL: thumbnail,
                            duration: 0, publishedAt: nil, viewCount: nil, category: nil)
    }

    static func preview(id: String) async throws -> YouTubeVideo {
        var components = URLComponents(string: "https://www.youtube.com/oembed")!
        components.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=" + id),
                                 URLQueryItem(name: "format", value: "json")]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        struct Preview: Decodable { let title: String; let author_name: String }
        let preview = try JSONDecoder().decode(Preview.self, from: data)
        return video(id: id, title: preview.title, author: preview.author_name)
    }
}

struct YouTubeLinkImportView: View {
    let onSave: (YouTubeVideo) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var link: String
    @State private var preview: YouTubeVideo?
    @State private var loading = false
    @State private var linkOnly = false

    init(initialText: String, onSave: @escaping (YouTubeVideo) -> Void) {
        self.onSave = onSave
        _link = State(initialValue: initialText)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Video link") {
                    TextField("youtube.com or youtu.be link", text: $link)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("YouTube link")
                    PasteButton(payloadType: String.self) { values in
                        if let first = values.first { link = first }
                    }
                }
                if let id = YouTubeLink.videoID(from: link) {
                    Section {
                        if loading {
                            ProgressView("Finding video…")
                        } else if let preview, preview.id == id {
                            Text(preview.title).font(.headline)
                            Text(preview.channelTitle).foregroundStyle(.secondary)
                        } else if linkOnly {
                            Text("YouTube couldn’t provide a preview. You can still save the link.").foregroundStyle(.secondary)
                        }
                        Button("Save to Favorites") {
                            let video = preview.flatMap { $0.id == id ? $0 : nil } ?? YouTubeLink.video(id: id)
                            onSave(video)
                            dismiss()
                        }
                        .disabled(loading)
                    }
                } else if !link.isEmpty {
                    Text("Enter a YouTube video, Short, or live link.").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Add YouTube link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task(id: YouTubeLink.videoID(from: link)) {
            preview = nil
            linkOnly = false
            loading = false
            guard let id = YouTubeLink.videoID(from: link) else { return }
            loading = true
            do {
                let result = try await YouTubeLink.preview(id: id)
                try Task.checkCancellation()
                preview = result
            } catch {
                guard !Task.isCancelled else { return }
                linkOnly = true
            }
            loading = false
        }
    }
}
