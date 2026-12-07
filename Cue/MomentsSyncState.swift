import Foundation

/// Existing saved moments keep their original IDs, media keys and date encoding.
nonisolated struct VideoBookmark: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let videoIdentifier: String
    let timestamp: TimeInterval
    let createdAt: Date

    init(id: UUID = UUID(), videoIdentifier: String, timestamp: TimeInterval, createdAt: Date = Date()) {
        self.id = id
        self.videoIdentifier = videoIdentifier
        self.timestamp = timestamp
        self.createdAt = createdAt
    }
}

nonisolated enum MomentsSyncError: LocalizedError {
    case invalidData, conflictingRecord, invalidConnection, storageUnavailable
    var errorDescription: String? {
        switch self {
        case .invalidData: return "The moments data could not be verified. Your saved moments are unchanged."
        case .conflictingRecord: return "Two copies of a moment disagree. Your saved moments are unchanged."
        case .invalidConnection: return "Enter an HTTPS server address and a valid recovery key."
        case .storageUnavailable: return "Moments could not be saved on this device. Free some space and try again."
        }
    }
}

/// This complete state is also the durable outbox. Tombstones never expire, so a
/// delayed request, offline device or restored old snapshot cannot revive a delete.
nonisolated struct MomentsSyncPayload: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var bookmarks: [VideoBookmark]
    var deletedIDs: [UUID]

    init(bookmarks: [VideoBookmark] = [], deletedIDs: [UUID] = []) {
        self.bookmarks = bookmarks
        self.deletedIDs = deletedIDs
    }

    func validated() throws -> Self {
        guard schemaVersion == 1, bookmarks.count <= 10_000, deletedIDs.count <= 50_000 else {
            throw MomentsSyncError.invalidData
        }
        let deleted = Set(deletedIDs)
        var records: [UUID: VideoBookmark] = [:]
        for bookmark in bookmarks {
            guard !bookmark.videoIdentifier.isEmpty, bookmark.videoIdentifier.utf8.count <= 1_024,
                  !bookmark.videoIdentifier.unicodeScalars.contains(where: { $0.value < 32 }),
                  bookmark.timestamp.isFinite, bookmark.timestamp >= 0, bookmark.timestamp <= 9_007_199_254_740_991,
                  bookmark.createdAt.timeIntervalSinceReferenceDate.isFinite,
                  abs(bookmark.createdAt.timeIntervalSinceReferenceDate) <= 9_007_199_254_740_991 else { throw MomentsSyncError.invalidData }
            if let existing = records[bookmark.id], existing != bookmark { throw MomentsSyncError.conflictingRecord }
            records[bookmark.id] = bookmark
        }
        // Same order as sorting by uuidString, without allocating two strings per comparison.
        let bookmarks = records.values.filter { !deleted.contains($0.id) }
            .map { ($0.id.uuidString, $0) }.sorted { $0.0 < $1.0 }.map(\.1)
        let deletedIDs = deleted.map { ($0.uuidString, $0) }.sorted { $0.0 < $1.0 }.map(\.1)
        return Self(bookmarks: bookmarks, deletedIDs: deletedIDs)
    }

    func merging(_ other: Self) throws -> Self {
        let lhs = try validated(), rhs = try other.validated()
        let deleted = Set(lhs.deletedIDs + rhs.deletedIDs)
        var records: [UUID: VideoBookmark] = [:]
        for bookmark in lhs.bookmarks + rhs.bookmarks where !deleted.contains(bookmark.id) {
            if let existing = records[bookmark.id], existing != bookmark { throw MomentsSyncError.conflictingRecord }
            records[bookmark.id] = bookmark
        }
        return try Self(bookmarks: Array(records.values), deletedIDs: Array(deleted)).validated()
    }

    /// Whether the acknowledged server state includes every current local change.
    func isIncluded(in acknowledged: Self) throws -> Bool {
        let local = try validated(), remote = try acknowledged.validated()
        let remoteDeleted = Set(remote.deletedIDs)
        let remoteRecords = Dictionary(uniqueKeysWithValues: remote.bookmarks.map { ($0.id, $0) })
        return Set(local.deletedIDs).isSubset(of: remoteDeleted) && local.bookmarks.allSatisfy {
            remoteDeleted.contains($0.id) || remoteRecords[$0.id] == $0
        }
    }
}

nonisolated struct MomentsSyncResponse: Codable, Sendable {
    let schemaVersion: Int
    let bookmarks: [VideoBookmark]
    let deletedIDs: [UUID]
    let revision: String
    let backedUpAt: String

    func verifiedPayload() throws -> MomentsSyncPayload {
        guard schemaVersion == 1, revision.count == 64,
              revision.allSatisfy({ $0.isHexDigit }), backupDate != nil else { throw MomentsSyncError.invalidData }
        return try MomentsSyncPayload(bookmarks: bookmarks, deletedIDs: deletedIDs).validated()
    }

    var backupDate: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: backedUpAt) ?? ISO8601DateFormatter().date(from: backedUpAt)
    }
}

nonisolated struct MomentsSyncDocument: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var state: MomentsSyncPayload
    var needsSync: Bool
    var acknowledgedRevision: String?
    var backedUpAt: Date?
    var backedUpCount: Int?
    var backupScope: String?

    init(state: MomentsSyncPayload, needsSync: Bool = true) {
        self.state = state
        self.needsSync = needsSync
    }

    mutating func merge(_ response: MomentsSyncResponse) throws {
        let remote = try response.verifiedPayload()
        let merged = try state.merging(remote)
        needsSync = try !merged.isIncluded(in: remote)
        state = merged
        acknowledgedRevision = response.revision
        backedUpAt = response.backupDate
        backedUpCount = remote.bookmarks.count
    }
}

nonisolated struct MomentsSyncDiskStore {
    let directory: URL
    var stateURL: URL { directory.appendingPathComponent("moments.json") }
    var migrationBackupURL: URL { directory.appendingPathComponent("legacy-videoBookmarks.json") }

    func load(legacyData: Data?) throws -> MomentsSyncDocument {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        if manager.fileExists(atPath: stateURL.path) {
            let data = try Data(contentsOf: stateURL)
            var document = try JSONDecoder().decode(MomentsSyncDocument.self, from: data)
            guard document.schemaVersion == 1 else { throw MomentsSyncError.invalidData }
            document.state = try document.state.validated()
            return document
        }
        let bookmarks: [VideoBookmark]
        if let legacyData {
            bookmarks = try JSONDecoder().decode([VideoBookmark].self, from: legacyData)
            if !manager.fileExists(atPath: migrationBackupURL.path) {
                try legacyData.write(to: migrationBackupURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        } else { bookmarks = [] }
        let document = MomentsSyncDocument(state: try MomentsSyncPayload(bookmarks: bookmarks).validated())
        try save(document)
        return document
    }

    func save(_ document: MomentsSyncDocument) throws {
        guard document.schemaVersion == 1 else { throw MomentsSyncError.invalidData }
        _ = try document.state.validated()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(document).write(to: stateURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// The shared catalog gives each item one globally unique publisher ID. The iOS
/// audio player adds an audio_ prefix; macOS uses libraryID directly. Keep wire
/// identifiers intact and apply this known equivalence only when reading/editing.
nonisolated enum MomentsMediaIdentity {
    static func canonicalIdentifier(_ identifier: String) -> String {
        var base = identifier
        if identifier.hasPrefix("audio_catalog:"), identifier.count > "audio_catalog:".count {
            base = String(identifier.dropFirst("audio_".count))
        }
        return aliasLock.withLock { aliases[base] } ?? base
    }

    /// A local copy's ID (Photos asset, `file:` path) → the catalog mix it is verified to be.
    /// Registered by each platform from its own local-copy matching, so moments and resume
    /// positions saved while playing the local copy use the catalog ID other devices share.
    private static let aliasLock = NSLock()
    nonisolated(unsafe) private static var aliases: [String: String] = [:]

    /// Replaces the aliases one source contributed (e.g. "mac-server", "ios-photos").
    static func setAliases(_ map: [String: String], source: String) {
        let changed: Bool = aliasLock.withLock {
            let valid = map.filter { $0.value.hasPrefix("catalog:") && $0.key != $0.value }
            let previous = sources[source] ?? [:]
            guard previous != valid else { return false }
            sources[source] = valid
            aliases = sources.values.reduce(into: [:]) { $0.merge($1) { first, _ in first } }
            generation += 1
            return true
        }
        if changed {
            DispatchQueue.main.async { NotificationCenter.default.post(name: .cueMediaAliasesDidChange, object: nil) }
        }
    }
    nonisolated(unsafe) private static var sources: [String: [String: String]] = [:]
    nonisolated(unsafe) private static var generation = 0
    /// Changes whenever the alias map does; caches keyed by canonical ID must check it.
    static var aliasGeneration: Int { aliasLock.withLock { generation } }

    /// The identifier to store for a new moment: the shared catalog ID when this is a known
    /// local copy, otherwise the identifier as given (including the iOS `audio_` spelling).
    static func storageIdentifier(_ identifier: String) -> String {
        aliasLock.withLock { aliases[identifier] } ?? identifier
    }
    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        canonicalIdentifier(lhs) == canonicalIdentifier(rhs)
    }
}

/// Resume positions exchanged through `/v1/progress/sync`: last writer wins per media key.
nonisolated struct PlaybackProgressEntry: Codable, Equatable, Sendable {
    var position: TimeInterval
    /// Unix seconds (not Swift reference-date seconds), so servers can read it directly.
    var updatedAt: Double
}

nonisolated struct PlaybackProgressPayload: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var entries: [String: PlaybackProgressEntry]

    init(entries: [String: PlaybackProgressEntry] = [:]) { self.entries = entries }
}

extension Notification.Name {
    nonisolated static let cueMediaAliasesDidChange = Notification.Name("CueMediaAliasesDidChange")
}

/// Names for moments ("the Moby drop"), exchanged through `/v1/notes/sync`. Kept apart from
/// the moment records so older app versions, which don't know names, keep syncing. Newest
/// `updatedAt` wins per moment ID; an empty `text` clears a name.
nonisolated struct MomentNoteEntry: Codable, Equatable, Sendable {
    var text: String
    /// Unix seconds.
    var updatedAt: Double
}

nonisolated struct MomentNotesPayload: Codable, Equatable, Sendable {
    var schemaVersion = 1
    var notes: [String: MomentNoteEntry]

    init(notes: [String: MomentNoteEntry] = [:]) { self.notes = notes }

    static let maxLength = 120

    /// What every server accepts: no control characters, at most 120 UTF-16 units (the Worker
    /// counts UTF-16, Python code points; UTF-16 is never smaller), trimmed.
    static func sanitized(_ name: String) -> String {
        var text = String(name.unicodeScalars.map { $0.value < 32 || $0.value == 127 ? " " : Character($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while text.utf16.count > maxLength { text.removeLast() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
