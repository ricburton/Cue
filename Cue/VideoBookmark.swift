//
//  VideoBookmark.swift
//  Cue
//
//  Bookmark data model and storage
//

import Foundation
import Combine

@MainActor
class BookmarkManager: ObservableObject {
    static let shared = BookmarkManager()

    @Published private(set) var bookmarks: [VideoBookmark] = [] {
        didSet { momentCounts = nil; bookmarksByMedia.removeAll(); namedByMedia.removeAll(); tracklistTexts.removeAll() }
    }
    private let userDefaultsKey = "videoBookmarks"
    private let progressKey = "playbackProgress"
    @Published private(set) var storageError: String?
    private(set) var syncDocument = MomentsSyncDocument(state: MomentsSyncPayload())
    private let momentsStore: MomentsSyncDiskStore
    private let defaults: UserDefaults
    private var hasLoadedDocument = false

    // Playback progress storage: [videoIdentifier: timestamp]
    private var playbackProgress: [String: TimeInterval] = [:]
    /// When each position was saved (Unix seconds), so the newest wins across devices.
    /// Positions saved before sync existed have no stamp and are never sent.
    private var progressUpdatedAt: [String: Double] = [:]
    private let progressUpdatedKey = "playbackProgressUpdatedAt"

    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        var support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        support.appendPathComponent(Bundle.main.bundleIdentifier ?? "Cue", isDirectory: true)
        #endif
        let location = directory ?? support.appendingPathComponent("Moments", isDirectory: true)
        momentsStore = MomentsSyncDiskStore(directory: location)
        loadBookmarks()
        loadPlaybackProgress()
        loadMomentNotes()
        // Grouping by canonical ID depends on the alias map; regroup when it changes.
        aliasObserver = NotificationCenter.default.publisher(for: .cueMediaAliasesDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.resetMediaCaches()
                    self.adoptLocalProgressUnderAliases()
                    self.objectWillChange.send()
                }
            }
    }
    private var aliasObserver: AnyCancellable?

    // MARK: - Public API

    /// Get all bookmarks for a specific video, sorted by timestamp
    func bookmarks(for videoIdentifier: String) -> [VideoBookmark] {
        // Players call this several times per 0.1 s tick; recompute only after bookmarks change.
        let cacheKey = MomentsMediaIdentity.canonicalIdentifier(videoIdentifier)
        if cacheAliasGeneration != MomentsMediaIdentity.aliasGeneration { resetMediaCaches() }
        if let cached = bookmarksByMedia[cacheKey] { return cached }
        var visibleSeconds = Set<Double>()
        // Several devices can save the same second. One is shown: the named one if any (so a
        // name given on another device isn't hidden behind an unnamed duplicate), else the oldest.
        let result = bookmarks
            .filter { MomentsMediaIdentity.matches($0.videoIdentifier, videoIdentifier) }
            .sorted {
                let (left, right) = (round($0.timestamp), round($1.timestamp))
                if left != right { return left < right }
                let (leftNamed, rightNamed) = (momentNotes[$0.id.uuidString]?.text.isEmpty == false,
                                               momentNotes[$1.id.uuidString]?.text.isEmpty == false)
                if leftNamed != rightNamed { return leftNamed }
                if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            }
            .filter { visibleSeconds.insert(round($0.timestamp)).inserted }
        bookmarksByMedia[cacheKey] = result
        return result
    }
    private var bookmarksByMedia: [String: [VideoBookmark]] = [:]
    /// Canonical grouping depends on the alias map, which can change underneath the caches.
    private var cacheAliasGeneration = MomentsMediaIdentity.aliasGeneration
    private func resetMediaCaches() {
        bookmarksByMedia.removeAll()
        namedByMedia.removeAll(); tracklistTexts.removeAll()
        momentCounts = nil
        cacheAliasGeneration = MomentsMediaIdentity.aliasGeneration
    }

    /// Visible hearts per media (the count `bookmarks(for:)` would return), for grid badges:
    /// one pass per change instead of a filter and sort per card per render.
    func momentCount(for videoIdentifier: String) -> Int {
        if cacheAliasGeneration != MomentsMediaIdentity.aliasGeneration { resetMediaCaches() }
        if momentCounts == nil {
            var seconds: [String: Set<Double>] = [:]
            for bookmark in bookmarks {
                seconds[MomentsMediaIdentity.canonicalIdentifier(bookmark.videoIdentifier), default: []].insert(round(bookmark.timestamp))
            }
            momentCounts = seconds.mapValues(\.count)
        }
        return momentCounts?[MomentsMediaIdentity.canonicalIdentifier(videoIdentifier)] ?? 0
    }
    private var momentCounts: [String: Int]?

    /// Add a bookmark at the current timestamp. Returns the moment at that second: the new
    /// one, or the one already there (nil if nothing could be saved).
    @discardableResult
    func addBookmark(videoIdentifier: String, timestamp: TimeInterval) -> VideoBookmark? {
        guard timestamp.isFinite, timestamp >= 0, timestamp <= 9_007_199_254_740_991 else { return nil }
        // Round to nearest second to avoid duplicate bookmarks
        let roundedTimestamp = round(timestamp)

        // Check if bookmark already exists at this timestamp (within 1 second)
        // The moment shown for that second (see `bookmarks(for:)`), so callers name the visible one.
        let existingBookmark = bookmarks(for: videoIdentifier).first { abs($0.timestamp - roundedTimestamp) < 1.0 }
            ?? bookmarks.first {
                MomentsMediaIdentity.matches($0.videoIdentifier, videoIdentifier) &&
                abs($0.timestamp - roundedTimestamp) < 1.0
            }

        if existingBookmark == nil {
            // A verified local copy of a catalog mix saves under the catalog ID, so it syncs.
            let bookmark = VideoBookmark(videoIdentifier: MomentsMediaIdentity.storageIdentifier(videoIdentifier),
                                         timestamp: roundedTimestamp)
            commitLocalChange(adding: [bookmark], deleting: [])
            return bookmarks.contains { $0.id == bookmark.id } ? bookmark : nil
        }
        return existingBookmark
    }

    /// Remove a specific bookmark
    func removeBookmark(_ bookmark: VideoBookmark) {
        // Several offline devices may save this same second with different UUIDs.
        // Present one heart, but preserve and tombstone every underlying identity.
        let duplicates = bookmarks.filter {
            MomentsMediaIdentity.matches($0.videoIdentifier, bookmark.videoIdentifier) && round($0.timestamp) == round(bookmark.timestamp)
        }.map(\.id)
        commitLocalChange(adding: [], deleting: duplicates + [bookmark.id])
    }

    /// Remove bookmark at specific timestamp (if exists)
    func removeBookmark(videoIdentifier: String, timestamp: TimeInterval) {
        let roundedTimestamp = round(timestamp)
        let removed = bookmarks.filter {
            MomentsMediaIdentity.matches($0.videoIdentifier, videoIdentifier) &&
            abs($0.timestamp - roundedTimestamp) < 1.0
        }
        commitLocalChange(adding: [], deleting: removed.map(\.id))
    }

    /// Check if a bookmark exists at the current timestamp
    func hasBookmark(videoIdentifier: String, timestamp: TimeInterval) -> Bool {
        // Players ask on every tick: use the memoized per-mix list, not a scan of every moment.
        let roundedTimestamp = round(timestamp)
        return bookmarks(for: videoIdentifier).contains { abs($0.timestamp - roundedTimestamp) < 1.0 }
    }

    /// The mix's named moments in order (its tracklist), memoized like `bookmarks(for:)` and
    /// cleared when moments or names change.
    func namedMoments(for videoIdentifier: String) -> [(moment: VideoBookmark, name: String)] {
        let key = MomentsMediaIdentity.canonicalIdentifier(videoIdentifier)
        if cacheAliasGeneration != MomentsMediaIdentity.aliasGeneration { resetMediaCaches() }
        if let cached = namedByMedia[key] { return cached }
        let result = bookmarks(for: videoIdentifier).compactMap { moment in name(for: moment).map { (moment, $0) } }
        namedByMedia[key] = result
        return result
    }
    private var namedByMedia: [String: [(moment: VideoBookmark, name: String)]] = [:]

    /// Get the next bookmark after the current timestamp
    func nextBookmark(videoIdentifier: String, afterTimestamp timestamp: TimeInterval) -> VideoBookmark? {
        return bookmarks(for: videoIdentifier)
            .first { $0.timestamp > timestamp + 0.5 } // Add small buffer to avoid same bookmark
    }

    /// Get the previous bookmark before the current timestamp
    func previousBookmark(videoIdentifier: String, beforeTimestamp timestamp: TimeInterval) -> VideoBookmark? {
        return bookmarks(for: videoIdentifier)
            .reversed()
            .first { $0.timestamp < timestamp - 0.5 } // Add small buffer to avoid same bookmark
    }

    /// Next/previous track for AirPods and the lock screen: moments are the tracks (as on the
    /// Mac). Previous goes to the moment before the one just passed if it started < 3 s ago.
    /// Nil when there's no moment that way, so callers fall back to a fixed skip.
    func trackTarget(videoIdentifier: String, from time: TimeInterval, forward: Bool) -> TimeInterval? {
        forward ? nextBookmark(videoIdentifier: videoIdentifier, afterTimestamp: time)?.timestamp
                : previousBookmark(videoIdentifier: videoIdentifier, beforeTimestamp: time - 3)?.timestamp
    }

    /// Remove all bookmarks for a specific video
    func removeAllBookmarks(for videoIdentifier: String) {
        commitLocalChange(adding: [], deleting: bookmarks.filter { MomentsMediaIdentity.matches($0.videoIdentifier, videoIdentifier) }.map(\.id))
    }

    // MARK: - Playback Progress

    /// Save current playback position. Catalog audio (`audio_catalog:`) and video (`catalog:`)
    /// share one canonical key, so the iPhone and Mac resume the same mix from one place.
    func savePlaybackProgress(videoIdentifier: String, timestamp: TimeInterval) {
        guard timestamp.isFinite, timestamp >= 0 else { return }
        let key = MomentsMediaIdentity.canonicalIdentifier(videoIdentifier)
        if key != videoIdentifier {
            playbackProgress.removeValue(forKey: videoIdentifier)
            progressUpdatedAt.removeValue(forKey: videoIdentifier)
        }
        guard playbackProgress[key] != timestamp else { return }
        let isFirst = playbackProgress[key] == nil
        playbackProgress[key] = timestamp
        progressUpdatedAt[key] = Date().timeIntervalSince1970
        savePlaybackProgressToDisk()
        // Lists showing progress (not @Published) refresh when a mix first gains a position.
        if isFirst { objectWillChange.send() }
    }

    /// Get saved playback position (returns 0 if not found)
    func getPlaybackProgress(videoIdentifier: String) -> TimeInterval {
        playbackProgress[MomentsMediaIdentity.canonicalIdentifier(videoIdentifier)] ?? playbackProgress[videoIdentifier] ?? 0
    }

    /// A position saved under a local copy's own ID before its alias was known moves to the
    /// catalog key when it is newer, so it isn't shadowed by an older synced one (and syncs).
    private func adoptLocalProgressUnderAliases() {
        var changed = false
        for (key, position) in playbackProgress {
            let canonical = MomentsMediaIdentity.canonicalIdentifier(key)
            guard canonical != key, canonical.hasPrefix("catalog:") else { continue }
            let localDate = progressUpdatedAt[key] ?? 0
            if playbackProgress[canonical] == nil || localDate > (progressUpdatedAt[canonical] ?? 0) {
                playbackProgress[canonical] = position
                progressUpdatedAt[canonical] = localDate > 0 ? localDate : Date().timeIntervalSince1970
            }
            playbackProgress.removeValue(forKey: key)
            progressUpdatedAt.removeValue(forKey: key)
            changed = true
        }
        if changed { savePlaybackProgressToDisk() }
    }

    /// Catalog positions, newest first (from this or other devices), for "Recently played".
    func recentCatalogProgress(limit: Int = 12) -> [(identifier: String, position: TimeInterval, date: Date)] {
        progressUpdatedAt
            .filter { $0.key.hasPrefix("catalog:") && (playbackProgress[$0.key] ?? 0) > 5 }
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map { ($0.key, playbackProgress[$0.key] ?? 0, Date(timeIntervalSince1970: $0.value)) }
    }

    // MARK: - Moment names

    /// Moment ID (uppercase UUID) → name, synced separately from the moments themselves.
    private var momentNotes: [String: MomentNoteEntry] = [:]
    private let momentNotesKey = "momentNotes"

    func name(for moment: VideoBookmark) -> String? {
        guard let text = momentNotes[moment.id.uuidString]?.text, !text.isEmpty else { return nil }
        return text
    }

    /// The named moment the playhead is in: the latest named moment at or before `time`.
    /// Named moments work as a hand-made tracklist ("Now: the Moby drop").
    func currentNamedMoment(videoIdentifier: String, at time: Double) -> String? {
        guard !momentNotes.isEmpty else { return nil }
        return namedMoments(for: videoIdentifier).last { $0.moment.timestamp <= time + 0.5 }?.name
    }

    /// The mix's named moments as a shareable tracklist ("1:00:00 the Moby drop" per line,
    /// the style YouTube chapters and tracklist sites use). Nil when nothing is named.
    func tracklistText(videoIdentifier: String, title: String) -> String? {
        // Menus build this on every render: memoized with the tracklist.
        let cacheKey = MomentsMediaIdentity.canonicalIdentifier(videoIdentifier) + "\u{0}" + title
        if let cached = tracklistTexts[cacheKey], namedByMedia[MomentsMediaIdentity.canonicalIdentifier(videoIdentifier)] != nil {
            return cached
        }
        let text = makeTracklistText(videoIdentifier: videoIdentifier, title: title)
        tracklistTexts[cacheKey] = text
        return text
    }
    private var tracklistTexts: [String: String?] = [:]

    private func makeTracklistText(videoIdentifier: String, title: String) -> String? {
        let named = namedMoments(for: videoIdentifier).map { ($0.moment.timestamp, $0.name) }
        guard !named.isEmpty else { return nil }
        let hours = (named.last?.0 ?? 0) >= 3_600
        let lines = named.map { seconds, name in
            let total = Int(seconds)
            let time = hours ? String(format: "%d:%02d:%02d", total / 3_600, total % 3_600 / 60, total % 60)
                             : String(format: "%02d:%02d", total / 60, total % 60)
            return "\(time) \(name)"
        }
        return ([title, ""] + lines).joined(separator: "\n")
    }

    /// Adds many named moments with one save and one sync (a pasted tracklist). A moment
    /// already at a second keeps its name if it has one. Returns how many moments were added
    /// or named.
    @discardableResult
    func addNamedMoments(videoIdentifier: String, _ entries: [(time: TimeInterval, name: String)]) -> Int {
        let existing = bookmarks(for: videoIdentifier)
        var bySecond: [Int: VideoBookmark] = [:]
        for moment in existing { bySecond[Int(moment.timestamp.rounded())] = moment }
        var adding: [VideoBookmark] = []
        var naming: [(VideoBookmark, String)] = []
        for entry in entries where entry.time.isFinite && entry.time >= 0 {
            let second = round(entry.time)
            let nearby = bySecond[Int(second)] ?? bySecond[Int(second) - 1].flatMap { abs($0.timestamp - second) < 1 ? $0 : nil }
                ?? bySecond[Int(second) + 1].flatMap { abs($0.timestamp - second) < 1 ? $0 : nil }
            if let nearby {
                if name(for: nearby) == nil { naming.append((nearby, entry.name)) }
                continue
            }
            let moment = VideoBookmark(videoIdentifier: MomentsMediaIdentity.storageIdentifier(videoIdentifier), timestamp: second)
            adding.append(moment)
            bySecond[Int(second)] = moment
            naming.append((moment, entry.name))
        }
        if !adding.isEmpty { commitLocalChange(adding: adding, deleting: []) }
        let saved = Set(bookmarks.map(\.id))
        let now = Date().timeIntervalSince1970
        var named = 0
        for (moment, text) in naming where saved.contains(moment.id) {
            let clean = MomentNotesPayload.sanitized(text)
            guard !clean.isEmpty else { continue }
            momentNotes[moment.id.uuidString] = MomentNoteEntry(text: clean, updatedAt: now)
            named += 1
        }
        if named > 0 {
            saveMomentNotes()
            objectWillChange.send()
            NotificationCenter.default.post(name: .cueMomentsDidChange, object: nil)
        }
        return max(named, adding.filter { saved.contains($0.id) }.count)
    }

    /// Sets (or, with an empty string, clears) a moment's name.
    func setName(_ name: String, for moment: VideoBookmark) {
        let text = MomentNotesPayload.sanitized(name)
        let key = moment.id.uuidString
        guard (momentNotes[key]?.text ?? "") != text else { return }
        momentNotes[key] = MomentNoteEntry(text: text, updatedAt: Date().timeIntervalSince1970)
        saveMomentNotes()
        objectWillChange.send()
        NotificationCenter.default.post(name: .cueMomentsDidChange, object: nil)
    }

    /// Re-sanitised on the way out, so a name stored by an older build can't make the
    /// servers refuse the whole payload.
    var syncableNotes: MomentNotesPayload {
        MomentNotesPayload(notes: momentNotes.mapValues { MomentNoteEntry(text: MomentNotesPayload.sanitized($0.text), updatedAt: $0.updatedAt) })
    }

    /// Adopts names another device set more recently. Returns how many changed.
    @discardableResult
    func applyRemoteNotes(_ remote: MomentNotesPayload) -> Int {
        var adopted = 0
        for (rawKey, entry) in remote.notes where UUID(uuidString: rawKey) != nil && entry.updatedAt.isFinite {
            let key = rawKey.uppercased()
            let text = MomentNotesPayload.sanitized(entry.text)
            if let local = momentNotes[key],
               local.updatedAt > entry.updatedAt || (local.updatedAt == entry.updatedAt && local.text >= text) { continue }
            momentNotes[key] = MomentNoteEntry(text: text, updatedAt: entry.updatedAt)
            adopted += 1
        }
        if adopted > 0 {
            saveMomentNotes()
            objectWillChange.send()
        }
        return adopted
    }

    private func saveMomentNotes() {
        // Names decide which duplicate is shown and make up the tracklist: recompute both.
        bookmarksByMedia.removeAll()
        namedByMedia.removeAll(); tracklistTexts.removeAll()
        if let data = try? JSONEncoder().encode(momentNotes) { defaults.set(data, forKey: momentNotesKey) }
    }

    private func loadMomentNotes() {
        guard let data = defaults.data(forKey: momentNotesKey),
              let decoded = try? JSONDecoder().decode([String: MomentNoteEntry].self, from: data) else { return }
        momentNotes = decoded
    }

    /// The most recently saved catalog position (from this or another device), if any.
    func latestCatalogProgress() -> (identifier: String, position: TimeInterval, date: Date)? {
        progressUpdatedAt
            .filter { $0.key.hasPrefix("catalog:") && (playbackProgress[$0.key] ?? 0) > 5 }
            .max { $0.value < $1.value }
            .map { ($0.key, playbackProgress[$0.key] ?? 0, Date(timeIntervalSince1970: $0.value)) }
    }

    /// When this position was last saved on any device, if it has been since sync existed.
    func playbackProgressDate(videoIdentifier: String) -> Date? {
        progressUpdatedAt[MomentsMediaIdentity.canonicalIdentifier(videoIdentifier)].map(Date.init(timeIntervalSince1970:))
    }

    /// Check if there's saved progress for a video
    func hasPlaybackProgress(videoIdentifier: String) -> Bool {
        getPlaybackProgress(videoIdentifier: videoIdentifier) > 5.0 // Only "progress" if more than 5 seconds in
    }

    // MARK: - Progress sync

    /// Positions worth sending to other devices: catalog mixes share IDs everywhere, whereas
    /// Photos identifiers and file paths only mean something on the device that wrote them.
    var syncableProgress: PlaybackProgressPayload {
        var entries: [String: PlaybackProgressEntry] = [:]
        for (key, position) in playbackProgress where key.hasPrefix("catalog:") {
            guard let updated = progressUpdatedAt[key] else { continue }
            entries[key] = PlaybackProgressEntry(position: position, updatedAt: updated)
        }
        return PlaybackProgressPayload(entries: entries)
    }

    /// Adopts positions another device saved more recently. Returns the number adopted.
    @discardableResult
    func applyRemoteProgress(_ remote: PlaybackProgressPayload) -> Int {
        var adopted = 0
        for (key, entry) in remote.entries where key.hasPrefix("catalog:") && entry.position.isFinite && entry.position >= 0 {
            // Same rule as the servers: newer wins, and a tie keeps the further position.
            if let local = progressUpdatedAt[key],
               local > entry.updatedAt || (local == entry.updatedAt && (playbackProgress[key] ?? 0) >= entry.position) { continue }
            playbackProgress[key] = entry.position
            progressUpdatedAt[key] = entry.updatedAt
            adopted += 1
        }
        if adopted > 0 {
            savePlaybackProgressToDisk()
            // Continue lists read progress directly; let them refresh.
            objectWillChange.send()
        }
        return adopted
    }

    // MARK: - Persistence

    private func commitLocalChange(adding: [VideoBookmark], deleting: [UUID]) {
        if !hasLoadedDocument { loadBookmarks() }
        guard hasLoadedDocument else { return }
        do {
            var updated = syncDocument
            updated.state = try updated.state.merging(MomentsSyncPayload(bookmarks: adding, deletedIDs: deleting))
            guard updated.state != syncDocument.state else { return }
            updated.needsSync = true
            try persist(updated)
            NotificationCenter.default.post(name: .cueMomentsDidChange, object: nil)
        } catch { storageError = error.localizedDescription }
    }

    func applySyncResponse(_ response: MomentsSyncResponse) throws {
        guard recoverStorage() else { throw MomentsSyncError.storageUnavailable }
        var updated = syncDocument
        // Merge into the latest document, including changes made during the request.
        try updated.merge(response)
        try persist(updated)
    }

    private func persist(_ document: MomentsSyncDocument) throws {
        let stateChanged = !hasLoadedDocument || document.state != syncDocument.state
        try momentsStore.save(document)
        syncDocument = document
        // Unchanged state (e.g. a poll that confirms nothing new) must not redraw every observer.
        if stateChanged || bookmarks != document.state.bookmarks {
            bookmarks = document.state.bookmarks
            // Retain a compatible local projection for existing exports and app versions.
            defaults.set(try JSONEncoder().encode(bookmarks), forKey: userDefaultsKey)
        }
        if storageError != nil { storageError = nil }
    }

    private func loadBookmarks() {
        let legacyData = defaults.data(forKey: userDefaultsKey)
        do {
            let document = try momentsStore.load(legacyData: legacyData)
            try persist(document)
            hasLoadedDocument = true
        } catch {
            // A corrupt/unreadable document must never be replaced with an empty one.
            bookmarks = legacyData.flatMap { try? JSONDecoder().decode([VideoBookmark].self, from: $0) } ?? []
            storageError = "Saved moments could not be opened. Existing data is preserved."
        }
    }

    private func savePlaybackProgressToDisk() {
        if let encoded = try? JSONEncoder().encode(playbackProgress) {
            defaults.set(encoded, forKey: progressKey)
        }
        if let encoded = try? JSONEncoder().encode(progressUpdatedAt) {
            defaults.set(encoded, forKey: progressUpdatedKey)
        }
    }

    private func loadPlaybackProgress() {
        guard let data = defaults.data(forKey: progressKey),
              let decoded = try? JSONDecoder().decode([String: TimeInterval].self, from: data) else {
            return
        }
        playbackProgress = decoded
        if let data = defaults.data(forKey: progressUpdatedKey),
           let stamps = try? JSONDecoder().decode([String: Double].self, from: data) {
            progressUpdatedAt = stamps
        }
        print("⏱️ Loaded playback progress for \(playbackProgress.count) tracks")
    }

    @discardableResult
    func recoverStorage() -> Bool {
        if !hasLoadedDocument { loadBookmarks() }
        guard hasLoadedDocument else { return false }
        if storageError != nil {
            do { try persist(syncDocument) }
            catch { storageError = error.localizedDescription; return false }
        }
        return true
    }

    func prepareForSync(scope: String) throws {
        guard recoverStorage() else { throw MomentsSyncError.storageUnavailable }
        guard syncDocument.backupScope != scope else { return }
        var updated = syncDocument
        updated.backupScope = scope
        updated.needsSync = true
        updated.acknowledgedRevision = nil
        updated.backedUpAt = nil
        updated.backedUpCount = nil
        try persist(updated)
    }
}

extension Notification.Name {
    nonisolated static let cueMomentsDidChange = Notification.Name("CueMomentsDidChange")
}
