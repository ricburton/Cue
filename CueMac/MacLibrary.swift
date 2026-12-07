//
//  MacLibrary.swift
//  CueMac
//
//  Long mixes from the Photos library and from files/folders the user adds.
//

import AppKit
import AVFoundation
import Combine
import OSLog
import Photos
import UniformTypeIdentifiers

let macLog = Logger(subsystem: "Cue.Mac", category: "Library")

struct MacMix: Identifiable, Hashable {
    enum Source: Hashable {
        case photos(localIdentifier: String)
        case file(URL)
        /// A mix on the Cue music server with no copy on this Mac (see MacServerLibrary).
        case server(CatalogMediaItem)
    }

    /// Also the moment/progress key in `BookmarkManager`.
    let id: String
    let title: String
    var duration: TimeInterval
    let source: Source
    let date: Date?
    /// An iCloud placeholder whose bytes aren't on this Mac yet. Duration is 0 until first played.
    var isInCloud = false
    /// A local movie file found to have no video track.
    var knownAudioOnly = false

    /// Video mixes vs audio-only mixes. Uses the file type for iCloud placeholders so
    /// nothing downloads just to sort the library.
    var hasVideo: Bool {
        switch source {
        case .photos: return true
        case .file(let url):
            return !knownAudioOnly && (UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) ?? false)
        case .server(let item): return item.kind != .audio
        }
    }

    var needsCloudDownload: Bool { isInCloud && MacMusicBackup.shared.localURL(for: self) == nil }

    var isCueMix: Bool {
        if case .file(let url) = source { return url.path.hasPrefix(MacLibrary.cueMixesFolder.path + "/") }
        return false
    }

    var isYouTubeDownload: Bool {
        if case .file(let url) = source { return url.path.hasPrefix(MacLibrary.youTubeFolder.path + "/") }
        return false
    }

    var isSoundCloudDownload: Bool {
        if case .file(let url) = source { return url.path.hasPrefix(MacLibrary.soundCloudFolder.path + "/") }
        return false
    }

    var isLinkDownload: Bool { isYouTubeDownload || isSoundCloudDownload }

    var sourceName: String {
        if MacMusicBackup.shared.localURL(for: self) != nil { return "Backed up on this Mac" }
        switch source {
        case .photos: return "Photos"
        case .file(let url):
            if isYouTubeDownload { return "YouTube" }
            if isSoundCloudDownload { return "SoundCloud" }
            return url.deletingLastPathComponent().lastPathComponent
        case .server(let item): return MacServerLibrary.shared.sourceName(for: item)
        }
    }
}

@MainActor
final class MacLibrary: ObservableObject {
    private enum Keys {
        static let minimumDuration = "macMinimumDuration"
        static let fileBookmarks = "macFileBookmarks"
        static let hiddenMixes = "macHiddenMixes"
        static let lastPlayed = "macLastPlayed"
        static let durations = "macFileDurations"
        /// [path: [duration, size, modified, audioOnly]]; a hit skips AVFoundation entirely.
        static let probes = "macFileProbes"
        static let verdicts = "macMusicVerdicts"
    }

    /// Discovered mixes are at least 30 minutes; explicit link downloads may be shorter.
    static let mixMinimum: TimeInterval = 1800

    static let durationChoices: [(label: String, seconds: TimeInterval)] = [
        ("Any length", 0), ("30 minutes", 1800), ("1 hour", 3600), ("2 hours", 7200)
    ]

    @Published private(set) var photoMixes: [MacMix] = []
    @Published private(set) var fileMixes: [MacMix] = []
    @Published private(set) var folders: [URL] = []
    @Published private(set) var photosAccess = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var isLoading = false
    /// Videos still waiting for the music check.
    @Published private(set) var checkingCount = 0
    /// Music-mix verdicts by mix id, from `MixClassifier`.
    @Published private(set) var verdicts: [String: Bool]
    @Published private(set) var lastPlayed: [String: Date]
    @Published var showImporter = false
    @Published var minimumDuration: TimeInterval {
        didSet {
            // The Photos fetch always uses `mixMinimum`; `mixes` applies this filter, so no refetch.
            UserDefaults.standard.set(minimumDuration, forKey: Keys.minimumDuration)
        }
    }

    private var phAssets: [String: PHAsset] = [:]
    private var avAssets: [String: AVAsset] = [:]
    private var accessedRoots: Set<URL> = []
    private var hidden: Set<String>
    private var serverChanges: AnyCancellable?
    private var linkDownloadRefreshGeneration = 0
    private var fileScanGeneration = 0
    private var hasLoadedPhotosInventory = false
    private var hasLoadedFilesInventory = false
    /// Posters and 10 s hover frames for every mix; bounded by decoded size (~200 MB).
    private let thumbnails: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 200 * 1_024 * 1_024
        return cache
    }()
    /// Preview reels per mix (cheap: compositions reference the source, no frames).
    private let previews: NSCache<NSString, AVComposition> = {
        let cache = NSCache<NSString, AVComposition>()
        cache.countLimit = 200
        return cache
    }()

    init() {
        let defaults = UserDefaults.standard
        minimumDuration = max(defaults.double(forKey: Keys.minimumDuration), 0)
        hidden = Set(defaults.stringArray(forKey: Keys.hiddenMixes) ?? [])
        verdicts = defaults.dictionary(forKey: Keys.verdicts) as? [String: Bool] ?? [:]
        lastPlayed = defaults.dictionary(forKey: Keys.lastPlayed) as? [String: Date] ?? [:]
        // Server mixes and duplicate decisions live in MacServerLibrary; redraw when they change.
        serverChanges = MacServerLibrary.shared.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // Every input to the derived lists is published (or sends objectWillChange), so any change drops the cache.
        listInvalidation = objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated {
                self?.listCache.removeAll()
                self?.idIndex = nil
            }
        }
    }

    /// Derived lists are read many times per render (sidebar badges, grids, the Moments badge per bookmark).
    private var listCache: [String: [MacMix]] = [:]
    private var idIndex: [String: MacMix]?
    private var listInvalidation: AnyCancellable?

    private func cached(_ key: String, _ build: () -> [MacMix]) -> [MacMix] {
        if let hit = listCache[key] { return hit }
        let value = build()
        listCache[key] = value
        return value
    }

    /// Every mix at or above the minimum length, longest first. Includes server mixes with no local copy.
    var mixes: [MacMix] { cached("mixes") {
        let server = MacServerLibrary.shared
        let locals = (photoMixes + fileMixes).filter { !server.verifiedVideoStandIns.contains($0.id) }
        return (locals + server.mixes)
            .filter { ($0.isLinkDownload || Self.hasUnknownAvailableLength($0) || $0.duration >= minimumDuration) && isMusic($0) && !hidden.contains($0.id) }
            .sorted { $0.duration > $1.duration }
    } }

    /// Video mixes (DJ sets, live performances). Home videos never appear: every
    /// mix has passed the music check or lives in Cue Mixes / on the server.
    var videos: [MacMix] { cached("videos") { mixes.filter(\.hasVideo) } }

    /// Audio-only mixes.
    var audioMixes: [MacMix] { cached("audio") { mixes.filter { !$0.hasVideo } } }

    /// Every playable local mix, independent of the shelf's minimum-duration filter.
    /// A cloud placeholder and an unfinished transfer are never downloaded music.
    var downloadedMixes: [MacMix] {
        let local = (photoMixes + fileMixes).filter {
            !hidden.contains($0.id) && isMusic($0) && offlineURL(for: $0) != nil
        }
        let localIDs = Set(local.map(\.id))
        let server = MacServerLibrary.shared
        let downloadedServer = MacServerCatalog.shared.items.compactMap { item -> MacMix? in
            let mix = MacMix(id: item.libraryID, title: item.title, duration: item.duration,
                             source: .server(item), date: nil)
            guard !hidden.contains(mix.id), offlineURL(for: mix) != nil else { return nil }
            // Only hide a server release when its stand-in is also available offline.
            if let duplicate = server.duplicates[item.id], localIDs.contains(duplicate.mixID) { return nil }
            return mix
        }
        return (local + downloadedServer).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    func isAvailableOffline(_ mix: MacMix) -> Bool { offlineURL(for: mix) != nil }

    private func offlineURL(for mix: MacMix) -> URL? {
        if let backup = MacMusicBackup.shared.localURL(for: mix) { return backup }
        let url: URL?
        switch mix.source {
        case .file(let file): url = file
        case .server(let item): url = MacServerLibrary.shared.localCopy(for: item)
        case .photos: url = (avAssets[mix.id] as? AVURLAsset)?.url
        }
        guard let url, url.isFileURL, !Self.isDataless(url),
              FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return url
    }

    /// Explicit downloads stay visible even when shorter than the mix-length filter.
    var youTubeMixes: [MacMix] {
        fileMixes.filter { $0.isYouTubeDownload && !hidden.contains($0.id) }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    var soundCloudMixes: [MacMix] {
        fileMixes.filter { $0.isSoundCloudDownload && !hidden.contains($0.id) }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Video mixes then audio mixes, for the All page.
    var allMedia: [MacMix] { cached("all") { videos + audioMixes } }

    /// The most recently played mix with progress to resume, for the Music hero.
    var resumeMix: MacMix? { inProgress.first }

    /// Mixes with saved progress, most recently played first.
    var inProgress: [MacMix] {
        let manager = BookmarkManager.shared
        return (photoMixes + fileMixes + MacServerLibrary.shared.mixes)
            .filter { manager.hasPlaybackProgress(videoIdentifier: $0.id) && !hidden.contains($0.id) && Self.isMix($0) && isMusic($0) }
            .sorted { recency($0, manager) > recency($1, manager) }
    }

    /// Played here, or (via progress sync) most recently saved on another device.
    private func recency(_ mix: MacMix, _ manager: BookmarkManager) -> Date {
        max(lastPlayed[mix.id] ?? .distantPast, manager.playbackProgressDate(videoIdentifier: mix.id) ?? .distantPast)
    }

    /// Everything in iCloud Drive/Cue Mixes, including mixes not downloaded yet.
    var cueMixes: [MacMix] {
        fileMixes.filter { $0.isCueMix && !hidden.contains($0.id) && Self.isMix($0) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Placeholders and known local server copies stay listed until their length is known.
    static func isMix(_ mix: MacMix) -> Bool {
        mix.isLinkDownload || hasUnknownAvailableLength(mix) || mix.duration >= mixMinimum
    }

    private static func hasUnknownAvailableLength(_ mix: MacMix) -> Bool {
        mix.duration == 0 && (mix.isInCloud || MacServerLibrary.shared.standsIn(mix.id))
    }

    func mix(withID id: String) -> MacMix? {
        if idIndex == nil {
            // Earlier sources win, matching the previous photos → files → server lookup order.
            idIndex = Dictionary((photoMixes + fileMixes).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        if let exact = idIndex?[id] ?? MacServerLibrary.shared.mix(withID: id) {
            return exact
        }
        // Only resolve the iPhone's catalog-audio spelling to an existing
        // catalog entry. Local file and Photos identities remain exact.
        let catalogID = MomentsMediaIdentity.canonicalIdentifier(id)
        guard catalogID.hasPrefix("catalog:") else { return nil }
        // A catalog mix this Mac holds locally is shown as the local copy, so moments saved on
        // other devices under the catalog ID belong to that local mix.
        // Only where the alias really points there (same recording), so the Moments page, the
        // player and the badges all group by the same canonical ID.
        if let local = MacServerLibrary.shared.standInMixID(forLibraryID: catalogID), local != id,
           MomentsMediaIdentity.canonicalIdentifier(local) == catalogID {
            return mix(withID: local)
        }
        guard catalogID != id else { return nil }
        return MacServerLibrary.shared.mix(withID: catalogID)
    }

    var hasPhotosAccess: Bool { photosAccess == .authorized || photosAccess == .limited }

    // MARK: - Loading

    func start() async {
        isLoading = true
        if hasPhotosAccess { await loadPhotos() }
        else { hasLoadedPhotosInventory = true }
        await loadFiles()
        startServerIfReady()
        isLoading = false
        MacMusicBackup.shared.start(library: self)
        await checkForMusic()
    }

    private func startServerIfReady() {
        guard hasLoadedPhotosInventory, hasLoadedFilesInventory else { return }
        MacServerLibrary.shared.start(library: self)
    }

    /// Cue Mixes and the Cue server are curated music (so is a local copy of a server mix);
    /// everything else must pass the music check.
    func isMusic(_ mix: MacMix) -> Bool {
        mix.isLinkDownload || mix.isCueMix || mix.isServer || MacServerLibrary.shared.standsIn(mix.id) || verdicts[mix.id] == true
    }

    private var mixesNeedingMusicCheck: [MacMix] {
        (photoMixes + fileMixes).filter {
            !$0.isLinkDownload && !$0.isCueMix && !$0.isInCloud && $0.duration >= Self.mixMinimum && verdicts[$0.id] == nil
        }
    }

    var uncheckedMusicCount: Int { mixesNeedingMusicCheck.count }

    /// Only completed readable checks become cached verdicts. Failed checks can retry.
    func checkForMusic() async {
        let pending = mixesNeedingMusicCheck
        guard !pending.isEmpty, checkingCount == 0, !Task.isCancelled else { return }
        checkingCount = pending.count
        defer { checkingCount = 0 }
        let assets = phAssets
        let stamps = Dictionary(uniqueKeysWithValues: pending.compactMap { mix in
            classificationStamp(for: mix).map { (mix.id, $0) }
        })
        await withTaskGroup(of: (MacMix, [Int64]?, Bool?).self) { group in
            var next = 0
            func enqueue() {
                guard next < pending.count, !Task.isCancelled else { return }
                let mix = pending[next]
                next += 1
                let stamp = stamps[mix.id]
                let phAsset: PHAsset? = if case .photos(let id) = mix.source { assets[id] } else { nil }
                group.addTask { (mix, stamp, await Self.classify(mix, phAsset: phAsset)) }
            }
            for _ in 0..<3 { enqueue() }
            for await (mix, stamp, verdict) in group {
                guard !Task.isCancelled else { group.cancelAll(); return }
                checkingCount -= 1
                // A manual decision, rescan, replacement or removal wins over this result.
                if let verdict, let stamp, verdicts[mix.id] == nil,
                   (photoMixes + fileMixes).contains(mix),
                   classificationStamp(for: mix) == stamp {
                    verdicts[mix.id] = verdict
                    UserDefaults.standard.set(verdicts, forKey: Keys.verdicts)
                }
                enqueue()
            }
        }
    }

    private func classificationStamp(for mix: MacMix) -> [Int64]? {
        switch mix.source {
        case .file(let url):
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_flags & 0x4000_0000 == 0 else { return nil }
            return [Int64(info.st_dev), Int64(info.st_ino), Int64(info.st_size),
                    Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec)]
        case .photos(let id):
            guard let asset = phAssets[id] else { return nil }
            return [Int64((asset.modificationDate ?? asset.creationDate ?? .distantPast).timeIntervalSince1970 * 1_000)]
        case .server: return []
        }
    }

    @concurrent nonisolated private static func classify(_ mix: MacMix, phAsset: PHAsset?) async -> Bool? {
        guard !Task.isCancelled else { return nil }
        switch mix.source {
        case .file(let url):
            return await MixClassifier.isMusicMix(AVURLAsset(url: url), name: mix.title, hasLocation: false)
        case .photos:
            let hasLocation = phAsset?.location != nil
            if hasLocation || MixClassifier.looksPersonal(name: mix.title) { return false }
            if let phAsset, let asset = await PhotosBridge.avAsset(for: phAsset, allowNetwork: false, timeout: 20) {
                return await MixClassifier.isMusicMix(asset, name: mix.title, hasLocation: hasLocation)
            }
            // Missing local originals cannot prove music or a negative verdict.
            return nil
        case .server: return true
        }
    }

    /// Manual override from the context menu.
    func setMusic(_ mix: MacMix, _ isMusic: Bool) {
        verdicts[mix.id] = isMusic
        UserDefaults.standard.set(verdicts, forKey: Keys.verdicts)
    }

    func requestPhotosAccess() async {
        photosAccess = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        macLog.info("Photos access: \(self.photosAccess.rawValue)")
        if hasPhotosAccess {
            await loadPhotos()
            await checkForMusic()
        }
    }

    func loadPhotos() async {
        guard hasPhotosAccess else { return }
        let started = Date()
        let fetched = await Self.fetchPhotoMixes()
        var assets: [String: PHAsset] = [:]
        for (mix, asset) in fetched { assets[mix.id] = asset }
        phAssets.merge(assets) { _, new in new }
        photoMixes = fetched.map(\.mix)
        hasLoadedPhotosInventory = true
        startServerIfReady()
        macLog.info("Loaded \(fetched.count) Photos mixes ≥ \(Int(Self.mixMinimum))s in \(Date().timeIntervalSince(started), format: .fixed(precision: 2))s")
    }

    /// The fetch plus a resource query per asset (for the original filename), off the main actor.
    @concurrent nonisolated private static func fetchPhotoMixes() async -> [(mix: MacMix, asset: PHAsset)] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "duration >= %f", mixMinimum)
        options.sortDescriptors = [NSSortDescriptor(key: "duration", ascending: false)]
        let result = PHAsset.fetchAssets(with: .video, options: options)
        var mixes: [(MacMix, PHAsset)] = []
        for index in 0..<result.count {
            let asset = result.object(at: index)
            let resource = PHAssetResource.assetResources(for: asset).first { $0.type == .video }
            let filename = resource.map { ($0.originalFilename as NSString).deletingPathExtension }
            let title = filename ?? asset.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "Video"
            mixes.append((MacMix(id: asset.localIdentifier, title: title, duration: asset.duration,
                                 source: .photos(localIdentifier: asset.localIdentifier), date: asset.creationDate), asset))
        }
        return mixes
    }

    func addFiles(_ urls: [URL]) async {
        var stored = UserDefaults.standard.array(forKey: Keys.fileBookmarks) as? [Data] ?? []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                stored.append(try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil))
                macLog.info("Added source \(url.path)")
            } catch {
                macLog.error("Bookmark failed for \(url.path): \(error.localizedDescription)")
            }
        }
        UserDefaults.standard.set(stored, forKey: Keys.fileBookmarks)
        await loadFiles()
        await checkForMusic()
    }

    func removeFolder(_ root: URL) {
        let stored = UserDefaults.standard.array(forKey: Keys.fileBookmarks) as? [Data] ?? []
        let kept = stored.filter { resolve($0)?.standardizedFileURL != root.standardizedFileURL }
        UserDefaults.standard.set(kept, forKey: Keys.fileBookmarks)
        Task { await loadFiles() }
    }

    /// Refresh only the two completed-download folders; never hydrate or scan other music.
    func refreshLinkDownloads() async {
        linkDownloadRefreshGeneration += 1
        let generation = linkDownloadRefreshGeneration
        let scanned = await Self.scan([Self.youTubeFolder, Self.soundCloudFolder], includeLinkDownloads: true)
        guard generation == linkDownloadRefreshGeneration, !Task.isCancelled else { return }
        let durations = UserDefaults.standard.dictionary(forKey: Keys.durations) as? [String: Double] ?? [:]
        let probes = UserDefaults.standard.dictionary(forKey: Keys.probes) as? [String: [Double]] ?? [:]
        var imported: [MacMix] = [], misses: [(Int, ScannedFile)] = []
        for file in scanned where !file.dataless {
            var mix = MacMix(id: "file:" + file.url.path, title: file.title,
                             duration: durations[file.url.path] ?? 0, source: .file(file.url), date: file.date)
            if let probe = probes[file.url.path], probe.count == 4,
               probe[1] == Double(file.size), probe[2] == file.modified {
                mix.duration = probe[0]
                mix.knownAudioOnly = probe[3] == 1
            } else {
                avAssets.removeValue(forKey: mix.id)
                misses.append((imported.count, file))
            }
            imported.append(mix)
        }
        // A completed user-selected import is available before optional metadata finishes.
        fileMixes = fileMixes.filter { !$0.isLinkDownload } + imported
        var updates: [String: [Double]] = [:]
        let files = Dictionary(uniqueKeysWithValues: misses.map { ($0.0, $0.1) })
        await withTaskGroup(of: (Int, (duration: Double, audioOnly: Bool)?).self) { group in
            var next = 0
            func enqueue() {
                guard next < misses.count else { return }
                let (index, file) = misses[next]; next += 1
                group.addTask { (index, await Self.probe(file.url)) }
            }
            for _ in 0..<4 { enqueue() }
            for await (index, result) in group {
                guard generation == linkDownloadRefreshGeneration, !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                if let result, let file = files[index] {
                    imported[index].duration = result.duration
                    imported[index].knownAudioOnly = result.audioOnly
                    updates[file.url.path] = [result.duration, Double(file.size), file.modified, result.audioOnly ? 1 : 0]
                    fileMixes = fileMixes.filter { !$0.isLinkDownload } + imported
                }
                enqueue()
            }
        }
        guard generation == linkDownloadRefreshGeneration, !Task.isCancelled else { return }
        cacheFileProbes(updates)
        fileMixes = fileMixes.filter { !$0.isLinkDownload } + imported
    }

    func hide(_ mix: MacMix) {
        hidden.insert(mix.id)
        UserDefaults.standard.set(Array(hidden), forKey: Keys.hiddenMixes)
        objectWillChange.send()
    }

    func markPlayed(_ mix: MacMix) {
        lastPlayed[mix.id] = Date()
        UserDefaults.standard.set(lastPlayed, forKey: Keys.lastPlayed)
    }

    private func resolve(_ data: Data) -> URL? {
        var stale = false
        return try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    private func loadFiles() async {
        // start(), addFiles and removeFolder can overlap; only the newest scan may publish.
        fileScanGeneration += 1
        let generation = fileScanGeneration
        let linkGeneration = linkDownloadRefreshGeneration
        let stored = UserDefaults.standard.array(forKey: Keys.fileBookmarks) as? [Data] ?? []
        let added = stored.compactMap(resolve)
        let builtIn = [Self.cueMixesFolder, Self.moviesFolder]
        for root in added where !accessedRoots.contains(root) && root.startAccessingSecurityScopedResource() {
            accessedRoots.insert(root)
        }

        let started = Date()
        let scanned = await Self.scan(builtIn + added + [Self.youTubeFolder, Self.soundCloudFolder], includeLinkDownloads: true)
        guard generation == fileScanGeneration else { return }

        let durations = UserDefaults.standard.dictionary(forKey: Keys.durations) as? [String: Double] ?? [:]
        let probes = UserDefaults.standard.dictionary(forKey: Keys.probes) as? [String: [Double]] ?? [:]
        var mixes: [MacMix] = []
        var misses: [(index: Int, file: ScannedFile)] = []
        for file in scanned where !Self.isLinkDownload(file.url) || !file.dataless {
            var mix = MacMix(id: "file:" + file.url.path, title: file.title,
                             duration: durations[file.url.path] ?? 0, source: .file(file.url), date: file.date)
            // Opening a dataless file downloads all of it, so never probe one just to list it.
            if file.dataless {
                mix.isInCloud = true
            } else if let probe = probes[file.url.path], probe.count == 4,
                      probe[1] == Double(file.size), probe[2] == file.modified {
                mix.duration = probe[0]
                mix.knownAudioOnly = probe[3] == 1
            } else {
                avAssets.removeValue(forKey: mix.id)
                misses.append((mixes.count, file))
            }
            mixes.append(mix)
        }

        // The complete inventory is known before slow duration/track probes finish.
        // Include completed link downloads so initial duplicate checks see those copies too.
        folders = added
        fileMixes = mixes.filter { !$0.isLinkDownload }
            + (linkGeneration == linkDownloadRefreshGeneration ? mixes.filter(\.isLinkDownload) : fileMixes.filter(\.isLinkDownload))
        hasLoadedFilesInventory = true
        startServerIfReady()

        // Probe new or changed files a few at a time, off the main actor.
        var updates: [String: [Double]] = [:]
        let missedFiles = Dictionary(uniqueKeysWithValues: misses.map { ($0.index, $0.file) })
        await withTaskGroup(of: (Int, (duration: Double, audioOnly: Bool)?).self) { group in
            var next = 0
            func enqueue() {
                guard next < misses.count else { return }
                let (index, file) = misses[next]
                next += 1
                group.addTask { (index, await Self.probe(file.url)) }
            }
            for _ in 0..<4 { enqueue() }
            for await (index, result) in group {
                guard generation == fileScanGeneration, !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                if let result, let file = missedFiles[index] {
                    mixes[index].duration = result.duration
                    mixes[index].knownAudioOnly = result.audioOnly
                    updates[file.url.path] = [result.duration, Double(file.size), file.modified, result.audioOnly ? 1 : 0]
                    fileMixes = mixes.filter { !$0.isLinkDownload }
                        + (linkGeneration == linkDownloadRefreshGeneration ? mixes.filter(\.isLinkDownload) : fileMixes.filter(\.isLinkDownload))
                }
                enqueue()
            }
        }
        guard generation == fileScanGeneration, !Task.isCancelled else { return }
        // Failed metadata cannot remove an existing file or overwrite its last known
        // duration. A newer completed-download refresh owns those links and their cache.
        cacheFileProbes(updates.filter { linkGeneration == linkDownloadRefreshGeneration || !Self.isLinkDownload(URL(fileURLWithPath: $0.key)) })
        folders = added
        fileMixes = mixes.filter { !$0.isLinkDownload }
            + (linkGeneration == linkDownloadRefreshGeneration ? mixes.filter(\.isLinkDownload) : fileMixes.filter(\.isLinkDownload))
        macLog.info("Loaded \(mixes.count) file mixes (\(mixes.filter(\.isInCloud).count) in iCloud, \(misses.count) probed) from \(added.count) added sources in \(Date().timeIntervalSince(started), format: .fixed(precision: 2))s")
    }

    private func cacheFileProbes(_ updates: [String: [Double]]) {
        guard !updates.isEmpty else { return }
        var durations = UserDefaults.standard.dictionary(forKey: Keys.durations) as? [String: Double] ?? [:]
        var probes = UserDefaults.standard.dictionary(forKey: Keys.probes) as? [String: [Double]] ?? [:]
        probes.merge(updates) { _, new in new }
        durations.merge(updates.mapValues { $0[0] }) { _, new in new }
        UserDefaults.standard.set(durations, forKey: Keys.durations)
        UserDefaults.standard.set(probes, forKey: Keys.probes)
    }

    nonisolated struct ScannedFile: Sendable {
        let url: URL
        let title: String
        let date: Date?
        let dataless: Bool
        let size: Int64
        let modified: Double
    }

    /// Directory walk, stat and title lookup, off the main actor. Link downloads have their own refresh.
    @concurrent nonisolated private static func scan(_ roots: [URL], includeLinkDownloads: Bool = false) async -> [ScannedFile] {
        var seen = Set<String>()
        var files: [ScannedFile] = []
        for root in roots {
            for url in mediaFiles(at: root) where seen.insert(url.path).inserted && (includeLinkDownloads || !isLinkDownload(url)) {
                var info = stat()
                let statted = stat(url.path, &info) == 0
                files.append(ScannedFile(
                    url: url, title: title(for: url),
                    date: (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
                    dataless: statted && info.st_flags & 0x4000_0000 != 0, // SF_DATALESS
                    size: statted ? Int64(info.st_size) : -1,
                    modified: statted ? Double(info.st_mtimespec.tv_sec) : -1))
            }
        }
        return files
    }

    /// Duration and whether a local file has no video track; nil when AVFoundation can't read it.
    @concurrent nonisolated private static func probe(_ url: URL) async -> (duration: Double, audioOnly: Bool)? {
        let asset = AVURLAsset(url: url)
        // This asset belongs only to this probe, so cancellation cannot disrupt a
        // cached preview/player asset. A missing callback must release its batch slot.
        defer { asset.cancelLoading() }
        guard let duration = await MacPlaybackDeadline.value(timeout: 15, shouldContinue: { true }, operation: {
            try? await asset.load(.duration).seconds
        }), duration.isFinite, duration > 0, !Task.isCancelled else { return nil }
        // Only a successful load with no video tracks means audio-only; a failed load keeps the file-type guess.
        let audioOnly = await MacPlaybackDeadline.value(timeout: 5, shouldContinue: { true }, operation: {
            (try? await asset.loadTracks(withMediaType: .video))?.isEmpty
        }) ?? false
        guard !Task.isCancelled else { return nil }
        return (duration, audioOnly)
    }

    /// Downloads an iCloud placeholder, then returns the mix with its real duration.
    func download(_ mix: MacMix, progress: @escaping (Double?) -> Void, shouldContinue: @escaping () -> Bool) async -> MacMix? {
        guard case .file(let url) = mix.source else { return mix }
        if let backup = MacMusicBackup.shared.localURL(for: mix) {
            var local = mix
            local.isInCloud = false
            avAssets[mix.id] = AVURLAsset(url: backup)
            return local
        }
        if Self.isDataless(url) {
            macLog.info("Downloading \(mix.title) from iCloud")
            do {
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
            } catch {
                // A coordinated read materializes the file for apps that can't ask iCloud directly.
                macLog.info("startDownloadingUbiquitousItem failed (\(error.localizedDescription)); using a coordinated read")
                Task.detached(priority: .userInitiated) {
                    var coordinationError: NSError?
                    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { _ in }
                    if let coordinationError { macLog.error("Coordinated read failed: \(coordinationError.localizedDescription)") }
                }
            }
            let total = Double((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            while Self.isDataless(url) {
                guard shouldContinue() else { return nil }
                let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey, .totalFileAllocatedSizeKey])
                if let error = values?.ubiquitousItemDownloadingError {
                    macLog.error("iCloud download failed: \(error.localizedDescription)")
                    return nil
                }
                let allocated = Double(values?.totalFileAllocatedSize ?? 0)
                progress(total > 0 && allocated > 0 ? min(allocated / total, 1) : nil)
                try? await Task.sleep(for: .milliseconds(500))
            }
            macLog.info("Downloaded \(mix.title)")
        }

        guard shouldContinue(), let metadata = await Self.probe(url), shouldContinue() else { return nil }
        let duration = metadata.duration
        avAssets[mix.id] = AVURLAsset(url: url)
        var durations = UserDefaults.standard.dictionary(forKey: Keys.durations) as? [String: Double] ?? [:]
        durations[url.path] = duration
        UserDefaults.standard.set(durations, forKey: Keys.durations)

        var updated = mix
        updated.duration = duration
        updated.knownAudioOnly = metadata.audioOnly
        updated.isInCloud = false
        if let index = fileMixes.firstIndex(where: { $0.id == mix.id }) { fileMixes[index] = updated }
        return updated
    }

    nonisolated static func isDataless(_ url: URL) -> Bool {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return false }
        return info.st_flags & 0x4000_0000 != 0 // SF_DATALESS
    }

    /// The real ~/Movies (not the sandbox container's), readable via the movies entitlement.
    nonisolated static let realHome: URL = {
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true)
    }()
    nonisolated static let moviesFolder = realHome.appendingPathComponent("Movies", isDirectory: true)
    nonisolated static let youTubeFolder = moviesFolder.appendingPathComponent("Cue YouTube", isDirectory: true)
    nonisolated static let soundCloudFolder = realHome.appendingPathComponent("Music/Cue SoundCloud", isDirectory: true)

    nonisolated private static func isLinkDownload(_ file: URL) -> Bool {
        file.path.hasPrefix(youTubeFolder.path + "/") || file.path.hasPrefix(soundCloudFolder.path + "/")
    }

    nonisolated private static func title(for file: URL) -> String {
        if isLinkDownload(file),
           let data = try? Data(contentsOf: file.deletingLastPathComponent().appendingPathComponent(".cue-source.json")),
           let metadata = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let title = metadata["title"] as? String, !title.isEmpty {
            return title
        }
        return file.deletingPathExtension().lastPathComponent
    }
    /// iCloud Drive/Cue Mixes, readable via a home-relative sandbox exception.
    nonisolated static let cueMixesFolder = realHome
        .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Cue Mixes", isDirectory: true)

    nonisolated private static func mediaFiles(at url: URL) -> [URL] {
        func isMedia(_ file: URL) -> Bool {
            // AVFoundation can't play Matroska/WebM, and Downie leaves partial downloads behind.
            guard !["mkv", "webm", "downiepart", "part"].contains(file.pathExtension.lowercased()) else { return false }
            let type = (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            return type?.conforms(to: .audiovisualContent) ?? false
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [] }
        guard isDirectory.boolValue else { return isMedia(url) ? [url] : [] }

        let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.contentTypeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var files: [URL] = []
        while let file = enumerator?.nextObject() as? URL, files.count < 2000 {
            // The TV/Music app libraries sit behind the Media & Apple Music permission; touching them prompts.
            if ["downiepart", "tvlibrary", "musiclibrary", "photoslibrary", "fcpbundle", "imovielibrary"].contains(file.pathExtension.lowercased())
                || ["TV", "Music", "Media.localized"].contains(file.lastPathComponent) {
                enumerator?.skipDescendants()
                continue
            }
            if isMedia(file) { files.append(file) }
        }
        return files
    }

    // MARK: - Assets and frames

    func asset(for mix: MacMix) async -> AVAsset? {
        if let backup = MacMusicBackup.shared.localURL(for: mix) { return AVURLAsset(url: backup) }
        if let cached = avAssets[mix.id] { return cached }
        if case .file(let url) = mix.source, !Self.isDataless(url) {
            let asset = AVURLAsset(url: url)
            avAssets[mix.id] = asset
            return asset
        }
        // Only a verified local copy; server playback goes through CatalogMediaTransfer instead.
        if case .server(let item) = mix.source { return MacServerLibrary.shared.localAsset(for: item) }
        guard case .photos(let id) = mix.source, let phAsset = phAssets[id] else { return nil }
        macLog.info("Requesting AVAsset for \(mix.title)")
        let asset = await PhotosBridge.avAsset(for: phAsset)
        if let asset { avAssets[mix.id] = asset } else { macLog.error("AVAsset request failed for \(mix.title)") }
        return asset
    }

    /// A muted preview that plays 3 s, jumps 5 min, plays 3 s… across the whole
    /// video, stitched into one composition so it loops without seeking.
    /// Never downloads: iCloud placeholders and cloud-only Photos originals return nil.
    func previewComposition(for mix: MacMix) async -> AVComposition? {
        let key = mix.id as NSString
        if let cached = previews.object(forKey: key) { return cached }
        guard mix.duration > 0 else { return nil }

        let asset: AVAsset?
        if let backup = MacMusicBackup.shared.localURL(for: mix) {
            asset = AVURLAsset(url: backup)
        } else {
        switch mix.source {
        case .file(let url):
            asset = Self.isDataless(url) ? nil : await self.asset(for: mix)
        case .photos(let id):
            if let cached = avAssets[mix.id] {
                asset = cached
            } else if let phAsset = phAssets[id] {
                asset = await PhotosBridge.avAsset(for: phAsset, allowNetwork: false, timeout: 15)
                if let asset { avAssets[mix.id] = asset }
            } else {
                asset = nil
            }
        case .server(let item):
            // Never streams: only a saved or already-local verified copy (audio has no video track).
            asset = MacServerLibrary.shared.localAsset(for: item)
        }
        }
        guard let asset, let composition = await PreviewReel.make(from: asset) else { return nil }
        previews.setObject(composition, forKey: key)
        return composition
    }

    /// Poster frame when `time` is nil, otherwise the frame at `time`.
    func thumbnail(for mix: MacMix, at time: TimeInterval? = nil, maxSize: CGSize = CGSize(width: 640, height: 360)) async -> NSImage? {
        let key = "\(mix.id)@\(time.map { String(Int($0)) } ?? "poster")" as NSString
        if let cached = thumbnails.object(forKey: key) { return cached }
        if case .file(let url) = mix.source, Self.isDataless(url), MacMusicBackup.shared.localURL(for: mix) == nil { return nil }

        var image: NSImage?
        if case .server(let item) = mix.source {
            image = await MacServerLibrary.shared.thumbnail(for: item, at: time, maxSize: maxSize)
        } else if time == nil, case .photos(let id) = mix.source, let phAsset = phAssets[id] {
            image = await PhotosBridge.image(for: phAsset, size: maxSize)
        } else if let asset = await asset(for: mix) {
            image = await FrameGrabber.frame(of: asset, at: time ?? PreviewReel.firstClip(duration: mix.duration), maxSize: maxSize)
        }
        if let image {
            let pixels = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh } ?? Int(image.size.width * image.size.height)
            thumbnails.setObject(image, forKey: key, cost: max(pixels, 1) * 4)
        }
        return image
    }
}

/// Photos callbacks arrive on background queues, so keep them out of main-actor isolation.
nonisolated enum PhotosBridge {
    static func avAsset(for asset: PHAsset, allowNetwork: Bool = true, timeout: TimeInterval = 120) async -> AVAsset? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        options.deliveryMode = .highQualityFormat
        options.version = .current

        let request = PhotosRequestBox()
        // Backing out of a cloud-only mix must stop Photos downloading a multi-GB original.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AVAsset?, Never>) in
                let once = ResumeOnce(continuation)
                request.onCancel = {
                    if once.resume(nil) { macLog.info("requestAVAsset cancelled") }
                }
                let requestID = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                    if let error = info?[PHImageErrorKey] as? Error {
                        macLog.error("requestAVAsset error: \(error.localizedDescription)")
                    }
                    once.resume(avAsset)
                }
                request.id = requestID
                if Task.isCancelled { request.cancel() }
                // requestAVAsset can hang indefinitely (see CLAUDE.md), so bound it.
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if once.resume(nil) {
                        macLog.error("requestAVAsset timed out")
                        PHImageManager.default().cancelImageRequest(requestID)
                    }
                }
            }
        } onCancel: {
            request.cancel()
        }
    }

    static func image(for asset: PHAsset, size: CGSize) async -> NSImage? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast

        return await withCheckedContinuation { (continuation: CheckedContinuation<NSImage?, Never>) in
            let once = ResumeOnce(continuation)
            PHImageManager.default().requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: options) { image, _ in
                once.resume(image)
            }
        }
    }
}

/// Lets a task-cancellation handler reach a Photos request that starts inside a continuation.
nonisolated final class PhotosRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var requestID: PHImageRequestID?
    private var cancelled = false
    private var cancelAction: (() -> Void)?

    var id: PHImageRequestID? {
        get { lock.withLock { requestID } }
        set { lock.withLock { requestID = newValue } }
    }
    var onCancel: (() -> Void)? {
        get { lock.withLock { cancelAction } }
        set { lock.withLock { cancelAction = newValue } }
    }

    func cancel() {
        let (id, action): (PHImageRequestID?, (() -> Void)?) = lock.withLock {
            cancelled = true
            return (requestID, cancelAction)
        }
        if let id { PHImageManager.default().cancelImageRequest(id) }
        action?()
    }
}

nonisolated final class ResumeOnce<T>: @unchecked Sendable {
    private var continuation: CheckedContinuation<T, Never>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<T, Never>) { self.continuation = continuation }

    @discardableResult
    func resume(_ value: T) -> Bool {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
        return pending != nil
    }
}

nonisolated enum PreviewReel {
    static let clipLength: TimeInterval = 3
    static let stride: TimeInterval = 300

    /// Skip intros: clips start 2 minutes in (proportionally earlier for short videos).
    static func firstClip(duration: TimeInterval) -> TimeInterval {
        duration >= 600 ? 120 : duration * 0.2
    }

    /// Skip outros and end screens.
    static func lastClipEnd(duration: TimeInterval) -> TimeInterval {
        duration - min(90, duration * 0.1)
    }

    /// Video-only composition of 3 s clips taken every 5 min through the body of the mix.
    @concurrent static func make(from asset: AVAsset) async -> AVComposition? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let duration = try? await asset.load(.duration).seconds, duration > clipLength,
              let transform = try? await track.load(.preferredTransform) else { return nil }

        let composition = AVMutableComposition()
        guard let output = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return nil
        }
        output.preferredTransform = transform

        var start = firstClip(duration: duration)
        let end = lastClipEnd(duration: duration)
        var cursor = CMTime.zero
        while start + clipLength <= end {
            let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                    duration: CMTime(seconds: clipLength, preferredTimescale: 600))
            do {
                try output.insertTimeRange(range, of: track, at: cursor)
                cursor = cursor + range.duration
            } catch {
                break
            }
            start += stride
        }
        return cursor > .zero ? composition : nil
    }
}

nonisolated enum FrameGrabber {
    @concurrent static func frame(of asset: AVAsset, at seconds: TimeInterval, maxSize: CGSize) async -> NSImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        let tolerance = CMTime(seconds: 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        guard let (cgImage, _) = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: .zero)
    }
}

func formatClock(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite else { return "0:00" }
    let total = max(0, Int(seconds))
    let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
}
