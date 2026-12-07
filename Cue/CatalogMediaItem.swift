import Foundation

/// Stable publisher identity is separate from immutable content identity (SHA-256).
nonisolated struct CatalogMediaItem: Codable, Identifiable, Equatable, Sendable {
    nonisolated enum Kind: String, Codable, Sendable { case audio, video }
    let id: String
    let kind: Kind
    let title: String
    let artist: String?
    let duration: Double
    let byteSize: Int64
    let sha256: String
    let url: URL
    let artworkURL: URL?
    let mimeType: String
    let fileExtension: String
    let version: String

    var libraryID: String { "catalog:\(id)" }

    func hasSameContent(as other: Self) -> Bool {
        sha256 == other.sha256 && byteSize == other.byteSize
    }

    func validate(allowLocalhost: Bool = false) throws {
        let safeID = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard !id.isEmpty, id.count <= 128, id.unicodeScalars.allSatisfy(safeID.contains),
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.count <= 500, !version.isEmpty, version.count <= 128,
              duration.isFinite, duration > 0, byteSize > 0, byteSize <= 5 * 1_024 * 1_024 * 1_024 * 1_024,
              sha256.count == 64, sha256.allSatisfy({ "0123456789abcdef".contains($0) }),
              !fileExtension.isEmpty, fileExtension.count <= 8,
              fileExtension.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              mimeType.hasPrefix(kind == .audio ? "audio/" : "video/"),
              Self.isAllowed(url, allowLocalhost: allowLocalhost),
              artworkURL.map({ Self.isAllowed($0, allowLocalhost: allowLocalhost) }) ?? true else {
            throw CatalogValidationError.invalidItem(id)
        }
    }

    static func isAllowed(_ url: URL, allowLocalhost: Bool) -> Bool {
        guard url.user == nil, url.password == nil, url.fragment == nil, let host = url.host, !host.isEmpty else { return false }
        return url.scheme == "https" || (allowLocalhost && url.scheme == "http" && ["localhost", "127.0.0.1", "::1"].contains(host))
    }
}

nonisolated struct MediaCatalog: Codable, Sendable {
    let schemaVersion: Int
    let version: String
    let items: [CatalogMediaItem]

    func validate(allowLocalhost: Bool = false) throws {
        guard schemaVersion == 1, !version.isEmpty, items.count <= 10_000,
              Set(items.map(\.id)).count == items.count else { throw CatalogValidationError.invalidCatalog }
        for item in items { try item.validate(allowLocalhost: allowLocalhost) }
    }
}

nonisolated enum CatalogValidationError: LocalizedError {
    case invalidCatalog, invalidItem(String)
    var errorDescription: String? {
        switch self {
        case .invalidCatalog: return "The shared library catalog is invalid or uses an unsupported version."
        case .invalidItem(let id): return "The shared library contains invalid media metadata (\(id))."
        }
    }
}

/// One atomic local snapshot keeps a saved version and its pending replacement
/// together, including when the replacement finishes after an offline relaunch.
nonisolated struct CatalogLibrarySnapshot: Codable {
    var catalog: MediaCatalog
    var pendingUpdates: [CatalogMediaItem] = []

    static func decode(_ data: Data, allowLocalhost: Bool) throws -> Self {
        let decoder = JSONDecoder()
        let snapshot: Self
        if let wrapped = try? decoder.decode(Self.self, from: data) { snapshot = wrapped }
        else { snapshot = Self(catalog: try decoder.decode(MediaCatalog.self, from: data)) }
        try snapshot.catalog.validate(allowLocalhost: allowLocalhost)
        let ids = Set(snapshot.catalog.items.map(\.id))
        guard snapshot.pendingUpdates.count <= ids.count,
              Set(snapshot.pendingUpdates.map(\.id)).count == snapshot.pendingUpdates.count else {
            throw CatalogValidationError.invalidCatalog
        }
        for update in snapshot.pendingUpdates {
            guard ids.contains(update.id) else { throw CatalogValidationError.invalidCatalog }
            try update.validate(allowLocalhost: allowLocalhost)
        }
        return snapshot
    }

    func adoptingCompletedUpdates(isSaved: (CatalogMediaItem) -> Bool) -> Self {
        let completed = Dictionary(uniqueKeysWithValues: pendingUpdates.filter(isSaved).map { ($0.id, $0) })
        return Self(catalog: MediaCatalog(schemaVersion: catalog.schemaVersion, version: catalog.version,
                                         items: catalog.items.map { completed[$0.id] ?? $0 }),
                    pendingUpdates: pendingUpdates.filter { completed[$0.id] == nil })
    }

    /// A download can finish after a catalog refresh has replaced its metadata.
    /// Keep that verified version reachable until the current version also saves.
    func reconcilingSavedItems(_ saved: [CatalogMediaItem]) -> Self {
        func isSaved(_ item: CatalogMediaItem) -> Bool { saved.contains { $0.hasSameContent(as: item) } }
        let adopted = adoptingCompletedUpdates(isSaved: isSaved)
        var updates = Dictionary(uniqueKeysWithValues: adopted.pendingUpdates.map { ($0.id, $0) })
        let savedByID = Dictionary(grouping: saved.sorted { $0.sha256 < $1.sha256 }, by: \.id)
        var items = adopted.catalog.items.map { current in
            guard !isSaved(current), let verified = savedByID[current.id]?.first else { return current }
            if updates[current.id] == nil { updates[current.id] = current }
            return verified
        }
        var ids = Set(items.map(\.id))
        items.append(contentsOf: saved.sorted { ($0.id, $0.sha256) < ($1.id, $1.sha256) }
            .filter { ids.insert($0.id).inserted })
        return Self(catalog: MediaCatalog(schemaVersion: adopted.catalog.schemaVersion,
                                         version: adopted.catalog.version, items: items),
                    pendingUpdates: updates.values.sorted { $0.id < $1.id })
    }
}
