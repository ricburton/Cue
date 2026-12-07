import Foundation

@main
struct VideoImageIdentityChecks {
    static func main() throws {
        func item(sha: String, url: String = "https://media.example.com/v1.mp4", version: String = "1") -> CatalogMediaItem {
            CatalogMediaItem(id: "same-mix", kind: .video, title: "Mix", artist: nil, duration: 7200,
                             byteSize: 12345, sha256: sha, url: URL(string: url)!, artworkURL: nil,
                             mimeType: "video/mp4", fileExtension: "mp4", version: version)
        }
        let v1 = item(sha: String(repeating: "a", count: 64))
        let v2 = item(sha: String(repeating: "b", count: 64), url: "https://media.example.com/v2.mp4", version: "2")
        let old = VideoImageSource(assetIdentifier: v1.libraryID, catalogItem: v1)
        let new = VideoImageSource(assetIdentifier: v2.libraryID, catalogItem: v2)
        precondition(old.assetIdentifier == new.assetIdentifier, "Bookmark and playback identity changed")
        precondition(old.contentIdentifier != new.contentIdentifier, "Changed bytes reused image identity")
        // A running view retains its exact source even after a catalog adopts v2.
        let saved = CatalogLibrarySnapshot(catalog: MediaCatalog(schemaVersion: 1, version: "1", items: [v1]), pendingUpdates: [v2])
        let adopted = saved.adoptingCompletedUpdates { $0.sha256 == v2.sha256 }
        precondition(adopted.catalog.items.first == v2)
        precondition(old.catalogItem == v1 && old.catalogItem?.url == v1.url)
        precondition(new.catalogItem == v2 && new.catalogItem?.url == v2.url)
        // A late v1 decoding result must neither satisfy nor overwrite a v2 request.
        var cache: [String: String] = [:]
        var checks = 5
        for timestamp in [0.0, 1.0, 13.25, 299.999, 300.0, 7200.0] {
            let oldKey = old.cacheKey(at: timestamp)
            let newKey = new.cacheKey(at: timestamp)
            precondition(oldKey != newKey)
            cache[newKey] = "v2 pixels"
            cache[oldKey] = "late v1 pixels"
            precondition(cache[newKey] == "v2 pixels" && cache[oldKey] == "late v1 pixels")
            checks += 2
        }
        let moved = item(sha: v1.sha256, url: "https://cdn.example.com/other.mp4", version: "new-url")
        let movedSource = VideoImageSource(assetIdentifier: moved.libraryID, catalogItem: moved)
        precondition(movedSource.contentIdentifier == old.contentIdentifier, "A URL-only change invalidated identical pixels")
        precondition(movedSource.catalogItem?.url == moved.url, "Decode source lost its captured URL")
        let photoID = "A1B2C3/L0/001"
        let photo = VideoImageSource(assetIdentifier: photoID)
        precondition(photo.assetIdentifier == photoID && photo.contentIdentifier == photoID && photo.catalogItem == nil)
        precondition(photo.cacheKey(at: 300) != new.cacheKey(at: 300))
        checks += 4
        print("PASS: \(checks) image identity checks: stable bookmark ID, same-ID/new-SHA isolation, exact captured decode version, late-result separation, same-bytes URL move, and Photos compatibility")
    }
}
