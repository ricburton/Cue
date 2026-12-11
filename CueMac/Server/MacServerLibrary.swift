//
//  MacServerLibrary.swift
//  CueMac
//
//  Lists every published video under its catalog ID. Verified files on this Mac
//  supply the bytes for playback. Local audio copies may stand in for audio
//  catalog entries. An audio recording never stands in for a video release.
//

import AppKit
import AVFoundation
import Combine
import OSLog
import Photos

/// Lets `MacMix.Source` carry a catalog item. Equal items always share id, SHA and size.
nonisolated extension CatalogMediaItem: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(sha256)
        hasher.combine(byteSize)
    }
}

extension MacMix {
    var serverItem: CatalogMediaItem? {
        if case .server(let item) = source { return item }
        return nil
    }

    var isServer: Bool { serverItem != nil }
}

@MainActor
final class MacServerLibrary: ObservableObject {
    static let shared = MacServerLibrary()

    enum Method: String {
        case sha256 = "SHA-256"
        case sizeAndTitle = "size + title (iCloud placeholder, not hashed)"
        case titleAndDuration = "title + duration"
        case cloudTitle = "title (iCloud placeholder, length unknown)"
    }

    struct Duplicate: Equatable {
        /// The local `MacMix.id` that stands in for the catalog entry.
        let mixID: String
        let localTitle: String
        let method: Method
    }

    /// Every published video, plus audio releases without a local representative.
    @Published private(set) var mixes: [MacMix] = []
    /// Catalog id → the local mix shown instead.
    @Published private(set) var duplicates: [String: Duplicate] = [:]
    /// Local mixes standing in for a server mix (they count as music).
    private(set) var standInIDs: Set<String> = []
    private(set) var transfer: CatalogMediaTransfer?

    private let catalog = MacServerCatalog.shared
    private let localCopies = CatalogLocalVideos.shared
    private weak var library: MacLibrary?
    private var subscriptions: Set<AnyCancellable> = []
    private var downloadStates: [String: CatalogDownloadState] = [:]
    private var isDeduping = false
    private var dedupAgain = false
    private var scheduled: Task<Void, Never>?
    private var localInventoryReady = false
    private var initialDiscovery: Task<Void, Never>?
    /// Photos local identifier → original file on this Mac (nil when only in iCloud).
    private var photoFiles: [String: URL?] = [:]
    private var photoMisses: [String: Date] = [:]
    private var loggedDecisions: [String: String] = [:]
    private let artwork = NSCache<NSString, NSImage>()

    private struct LocalFile {
        let mix: MacMix
        let url: URL
        let size: Int64
        let isDataless: Bool
    }

    private init() {
        // Make the bundled or saved catalog browsable while Photos and files are being scanned.
        mixes = catalog.items.map(Self.serverMix)
    }

    private static func serverMix(_ item: CatalogMediaItem) -> MacMix {
        MacMix(id: item.libraryID, title: item.title, duration: item.duration, source: .server(item), date: nil)
    }

    private(set) var verifiedVideoStandIns = Set<String>()

    // MARK: - Lifecycle

    /// Browse server releases immediately. Saving and matching still wait for the local inventory.
    func start(library: MacLibrary, localInventory: Task<Void, Never>) {
        guard self.library == nil else { return }
        self.library = library
        serverLog.info("Server library starting with \(self.catalog.items.count) catalog items")
        library.$fileMixes.combineLatest(library.$photoMixes).dropFirst()
            .sink { [weak self] _, _ in self?.scheduleDedup() }
            .store(in: &subscriptions)
        catalog.$items.dropFirst()
            .sink { [weak self] incoming in
                guard let self else { return }
                // Published items arrive before their backing property changes. Use the delivered
                // value so new releases appear even when local Photos lookups are still outstanding.
                self.mixes = incoming.filter { $0.kind == .video || self.duplicates[$0.id] == nil }.map(Self.serverMix)
                self.scheduleDedup()
            }
            .store(in: &subscriptions)
        localCopies.$revision.dropFirst()
            .sink { [weak self] _ in self?.scheduleDedup() }
            .store(in: &subscriptions)
        initialDiscovery = Task {
            await localInventory.value
            localInventoryReady = true
            await dedup()
            startTransfer()
        }
        // New server mixes must not wait for local Photos callbacks or file hashing.
        Task {
            await refreshCatalog()
            // A Mac can stay open for days; keep picking up newly published mixes.
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30 * 60)) }
                catch { return }
                await refreshCatalog()
            }
        }
    }

    private var lastCatalogRefresh: Date?

    /// A first selection must use known local copies before a transfer can restore other saves.
    func prepareForPlayback() async { await initialDiscovery?.value }

    /// Throttled catalog refresh, also run when Cue becomes active.
    func refreshCatalogIfStale() {
        guard library != nil, Date().timeIntervalSince(lastCatalogRefresh ?? .distantPast) > 10 * 60 else { return }
        Task { await refreshCatalog() }
    }

    private func refreshCatalog() async {
        lastCatalogRefresh = Date()
        await catalog.refresh { [weak self] in self?.localCopy(for: $0) != nil }
        scheduleDedup()
    }

    /// A manual retry also rechecks local originals that have become available since launch.
    func retryCatalog() async { await refreshCatalog() }

    /// The offline transfer starts only after local copies are known, so it never resumes
    /// downloading something this Mac already has.
    private func startTransfer() {
        guard transfer == nil else { return }
        let transfer = CatalogMediaTransfer.shared
        self.transfer = transfer
        catalog.track(savedItems: transfer.$savedItems)
        transfer.$statesBySHA
            .sink { [weak self] states in
                guard let self, states != self.downloadStates else { return }
                for (sha, state) in states where self.downloadStates[sha]?.phase != state.phase {
                    let title = self.catalog.items.first { $0.sha256 == sha }?.title ?? sha
                    serverLog.info("Offline copy of \(title, privacy: .public): \(state.phase.rawValue, privacy: .public)")
                }
                self.downloadStates = states
                self.objectWillChange.send()
            }
            .store(in: &subscriptions)
    }

    // MARK: - Queries

    func mix(withID id: String) -> MacMix? { mixes.first { $0.id == id } }

    /// The local mix standing in for a catalog ID (`catalog:<id>`), if this Mac has a copy.
    func standInMixID(forLibraryID libraryID: String) -> String? {
        guard libraryID.hasPrefix("catalog:") else { return nil }
        return duplicates[String(libraryID.dropFirst("catalog:".count))]?.mixID
    }

    func standsIn(_ mixID: String) -> Bool { standInIDs.contains(mixID) }

    /// A verified copy playable without the server: the offline save, or an identical file already on this Mac.
    func localCopy(for item: CatalogMediaItem) -> URL? {
        transfer?.localURL(for: item) ?? localCopies.localURL(for: item)
    }

    func localAsset(for item: CatalogMediaItem) -> AVAsset? {
        localCopy(for: item).map { AVURLAsset(url: $0) }
    }

    func sourceName(for item: CatalogMediaItem) -> String {
        guard let state = transfer?.state(for: item) else {
            return localCopy(for: item) == nil ? "Cue Server" : "Cue Server · Saved"
        }
        switch state.phase {
        case .saved: return "Cue Server · Saved"
        case .saving: return "Cue Server · Saving \(Int(state.progress * 100))%"
        case .verifying: return "Cue Server · Verifying"
        case .failed: return "Cue Server · Not saved"
        }
    }

    /// Artwork for the poster; frames come from a verified local copy when there is one.
    func thumbnail(for item: CatalogMediaItem, at time: TimeInterval?, maxSize: CGSize) async -> NSImage? {
        if time == nil, let image = await artwork(for: item) { return image }
        if item.kind == .video, let asset = localAsset(for: item),
           let frame = await FrameGrabber.frame(of: asset, at: time ?? PreviewReel.firstClip(duration: item.duration), maxSize: maxSize) {
            return frame
        }
        return time == nil ? nil : await artwork(for: item)
    }

    /// Requires the current item to become ready within the deadline; cancellation,
    /// replacement, failure and an elapsed deadline all return false.
    static func isPlayable(_ item: AVPlayerItem, in player: AVPlayer, timeout: TimeInterval = 30) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !Task.isCancelled, player.currentItem === item {
            switch item.status {
            case .readyToPlay: return true
            case .failed:
                serverLog.error("Mix failed to load: \(item.error?.localizedDescription ?? "unknown error", privacy: .public)")
                return false
            case .unknown:
                guard Date() < deadline else { return false }
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return false }
            @unknown default: return false
            }
        }
        return false
    }

    private func artwork(for item: CatalogMediaItem) async -> NSImage? {
        guard let url = item.artworkURL else { return nil }
        let key = url.absoluteString as NSString
        if let cached = artwork.object(forKey: key) { return cached }
        // Artwork is immutable (content-addressed), so the URL cache keeps it for offline use.
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 30)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, let image = NSImage(data: data) else { return nil }
        artwork.setObject(image, forKey: key)
        return image
    }

    // MARK: - Duplicate detection

    private func scheduleDedup() {
        guard localInventoryReady else { return }
        scheduled?.cancel()
        scheduled = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            await dedup()
        }
    }

    private func dedup() async {
        guard !isDeduping else { dedupAgain = true; return }
        isDeduping = true
        repeat {
            dedupAgain = false
            await dedupPass()
        } while dedupAgain
        isDeduping = false
    }

    private func dedupPass() async {
        guard let library else { return }
        let items = catalog.items
        let locals = library.fileMixes + library.photoMixes
        let files: [LocalFile] = library.fileMixes.compactMap { mix in
            guard case .file(let url) = mix.source else { return nil }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil } // Metadata only: never reads a placeholder.
            return LocalFile(mix: mix, url: url, size: Int64(info.st_size), isDataless: info.st_flags & 0x4000_0000 != 0)
        }
        let photoCandidates = library.photoMixes.compactMap { mix -> CatalogLocalVideos.Candidate? in
            guard case .photos(let id) = mix.source, let url = photoFiles[id] ?? nil else { return nil }
            return .init(url: url, mixID: mix.id)
        }
        localCopies.register(files.filter { !$0.isDataless }.map { .init(url: $0.url, mixID: $0.mix.id) } + photoCandidates,
                             libraryMixIDs: Set(locals.map(\.id)))

        // Fast rules first so duplicates never flash in the grid while files are hashed.
        publish(match(items, files: files, locals: locals), items: items)

        await resolvePhotoFiles(items: items, photos: library.photoMixes)

        // Byte-identical copies: SHA-256 of same-size local files (cached per file).
        var verified = 0
        for item in items where localCopies.localURL(for: item) == nil {
            let sizes = localCopies.sizes(for: item)
            var candidates = files.filter { !$0.isDataless && sizes.contains($0.size) }
                .map { CatalogLocalVideos.Candidate(url: $0.url, mixID: $0.mix.id) }
            candidates += photosCandidates(for: item, sizes: sizes, photos: library.photoMixes)
            guard !candidates.isEmpty else { continue }
            if await localCopies.verify(item, candidates: candidates) != nil { verified += 1 }
        }
        guard catalog.items == items else { dedupAgain = true; return }
        if verified > 0 {
            publish(match(items, files: files, locals: locals), items: items)
        }
    }

    private func match(_ items: [CatalogMediaItem], files: [LocalFile], locals: [MacMix]) -> [String: Duplicate] {
        let byID = Dictionary(locals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let titles = Dictionary(locals.map { ($0.id, MacServerMatching.normalizedTitle($0.title)) }, uniquingKeysWith: { first, _ in first })
        var found: [String: Duplicate] = [:]

        for item in items {
            let title = MacServerMatching.normalizedTitle(item.title)
            let sizes = localCopies.sizes(for: item)
            func titleMatches(_ mix: MacMix) -> Bool { MacServerMatching.titlesMatch(titles[mix.id] ?? "", title) }

            // 1. A byte-identical file, proven by SHA-256 (published file or its original master).
            if let mixID = localCopies.localMixID(for: item), let mix = byID[mixID], mix.hasVideo == (item.kind == .video) {
                found[item.id] = Duplicate(mixID: mix.id, localTitle: mix.title, method: .sha256)
            // 2. An iCloud placeholder with exactly the right size and title. Hashing it would download it.
            } else if item.kind == .video {
                // Keep every published video under its catalog ID. Only exact local files can replace its bytes.
                continue
            } else if let file = files.first(where: { !$0.mix.hasVideo && $0.isDataless && sizes.contains($0.size) && titleMatches($0.mix) }) {
                found[item.id] = Duplicate(mixID: file.mix.id, localTitle: file.mix.title, method: .sizeAndTitle)
            // 3. The same title and the same length: another encode or download of the same video.
            } else if let mix = locals.first(where: { !$0.hasVideo && MacServerMatching.durationsMatch($0.duration, item.duration) && titleMatches($0) }) {
                found[item.id] = Duplicate(mixID: mix.id, localTitle: mix.title, method: .titleAndDuration)
            // 4. An iCloud placeholder whose length isn't known yet, with an identical, distinctive title.
            } else if MacServerMatching.isDistinctive(title),
                      let file = files.first(where: { !$0.mix.hasVideo && $0.isDataless && $0.mix.duration == 0 && titles[$0.mix.id] == title }) {
                found[item.id] = Duplicate(mixID: file.mix.id, localTitle: file.mix.title, method: .cloudTitle)
            }
        }

        return found
    }

    private func publish(_ found: [String: Duplicate], items: [CatalogMediaItem]) {
        let visible = items.filter { $0.kind == .video || found[$0.id] == nil }.map(Self.serverMix)
        verifiedVideoStandIns = Set(items.filter { $0.kind == .video }.compactMap { found[$0.id]?.mixID })
        let decisionsChanged = found != duplicates || visible.map(\.id) != mixes.map(\.id)
        standInIDs = Set(found.values.map(\.mixID))
        if found != duplicates { duplicates = found }
        // Moments and resume positions on a local copy use the shared catalog ID, but only for
        // matches that are the same recording (not a title-only guess or the other release).
        let strong: Set<Method> = [.sha256, .sizeAndTitle, .titleAndDuration]
        var aliases: [String: String] = [:]
        for item in items {
            guard let duplicate = found[item.id], strong.contains(duplicate.method) else { continue }
            aliases[duplicate.mixID] = aliases[duplicate.mixID] ?? item.libraryID
        }
        MomentsMediaIdentity.setAliases(aliases, source: "mac-server")
        if decisionsChanged { serverLog.info("Moments on \(aliases.count) local copies use their catalog ID") }
        if visible != mixes { mixes = visible }
        guard decisionsChanged || loggedDecisions.isEmpty else { return }

        for item in items {
            let decision = found[item.id].map { "matched local copy \"\($0.localTitle)\" [\($0.mixID.hasPrefix("file:") ? "file" : "Photos")] via \($0.method.rawValue)" }
                ?? "merged as server mix"
            guard loggedDecisions[item.id] != decision else { continue }
            loggedDecisions[item.id] = decision
            serverLog.info("[\(item.kind.rawValue, privacy: .public)] \(item.title, privacy: .public) (\(formatClock(item.duration), privacy: .public)): \(decision, privacy: .public)")
        }
        var methods: [String: Int] = [:]
        for duplicate in found.values { methods[duplicate.method.rawValue, default: 0] += 1 }
        let breakdown = methods.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
        serverLog.info("Server mixes: \(items.count) in catalog, \(visible.count) merged, \(found.count) hidden as duplicates (\(breakdown, privacy: .public))")
    }

    /// One bounded, local-only batch, regardless of how many catalog entries share a recording.
    private func resolvePhotoFiles(items: [CatalogMediaItem], photos: [MacMix]) async {
        guard library?.hasPhotosAccess == true else { return }
        let currentIDs = Set(photos.compactMap { mix -> String? in
            guard case .photos(let id) = mix.source else { return nil }
            return id
        })
        photoFiles = photoFiles.filter { currentIDs.contains($0.key) }
        photoMisses = photoMisses.filter { currentIDs.contains($0.key) }
        let durations = items.filter { $0.kind == .video }.map(\.duration)
        let ids = Set(photos.compactMap { mix -> String? in
            guard case .photos(let id) = mix.source,
                  durations.contains(where: { MacServerMatching.durationsWorthHashing(mix.duration, $0) }) else { return nil }
            if let cached = photoFiles[id] {
                guard cached == nil, Date().timeIntervalSince(photoMisses[id] ?? .distantPast) >= 60 else { return nil }
            }
            return id
        })
        await withTaskGroup(of: (String, URL?).self) { group in
            for id in ids {
                group.addTask { (id, await PhotosOriginal.fileURL(localIdentifier: id, timeout: 5)) }
            }
            for await (id, url) in group {
                guard !Task.isCancelled else { continue }
                photoFiles[id] = .some(url)
                photoMisses[id] = url == nil ? Date() : nil
            }
        }
    }

    /// Cached Photos originals of the right size; never requests or downloads cloud files.
    private func photosCandidates(for item: CatalogMediaItem, sizes: Set<Int64>, photos: [MacMix]) -> [CatalogLocalVideos.Candidate] {
        guard item.kind == .video, library?.hasPhotosAccess == true else { return [] }
        return photos.compactMap { mix in
            guard MacServerMatching.durationsWorthHashing(mix.duration, item.duration),
                  case .photos(let id) = mix.source, let url = photoFiles[id] ?? nil,
                  let stamp = CatalogLocalFileStamp.read(url), sizes.contains(stamp.size) else { return nil }
            return .init(url: url, mixID: mix.id)
        }
    }

}

/// Photos callbacks arrive off the main thread.
nonisolated enum PhotosOriginal {
    /// The original file of a Photos video, only if it's already on this Mac (network access disabled).
    static func fileURL(localIdentifier: String, timeout: TimeInterval = 15) async -> URL? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else { return nil }
        let url = await PhotosVideoURLRequest.load(asset, networkAllowed: false, timeout: timeout)
        return url?.isFileURL == true ? url : nil
    }
}
