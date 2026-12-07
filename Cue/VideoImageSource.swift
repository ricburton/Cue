import Foundation

/// Immutable image-decoding input. Library IDs belong to bookmarks/playback;
/// content IDs belong only to pixels, tasks, and GPU textures.
nonisolated struct VideoImageSource: Equatable, Sendable {
    let assetIdentifier: String
    let catalogItem: CatalogMediaItem?

    init(assetIdentifier: String, catalogItem: CatalogMediaItem? = nil) {
        self.assetIdentifier = assetIdentifier
        self.catalogItem = catalogItem
    }

    var contentIdentifier: String {
        guard let item = catalogItem else { return assetIdentifier }
        return "\(item.libraryID)|sha256:\(item.sha256)"
    }

    func cacheKey(at timestamp: TimeInterval) -> String {
        "\(contentIdentifier.count):\(contentIdentifier)|\(Int64((max(0, timestamp) * 600).rounded(.down)))"
    }
}
