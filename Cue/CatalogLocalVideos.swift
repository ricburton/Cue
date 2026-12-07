import Foundation
import Combine
import Photos
import AVFoundation

@MainActor
final class CatalogLocalVideos: ObservableObject {
    static let shared = CatalogLocalVideos()
    enum CheckState: Equatable { case checking, found, notFound, unavailable }
    @Published private(set) var revision = 0
    @Published private(set) var checks: [String: CheckState] = [:]
    private var reconciliationTask: Task<Void, Never>?
    private var hasCompletedReconciliation = false
    private var requestedSignature: String?
    private var reconciledSignature: String?

    /// What a scan's result depends on: the catalog's videos, the imported Photos videos and
    /// the Documents folder's contents (its modification date changes on add/remove).
    private func reconcileSignature(_ items: [CatalogMediaItem]) -> String {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let modified = (try? documents.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        let videos = items.filter { $0.kind == .video }.map(key).sorted()
        let imported = UserDefaults.standard.stringArray(forKey: "savedVideoIdentifiers") ?? []
        return (videos + ["|"] + imported + ["|", String(modified), String(photosAuthorized)]).joined(separator: ",")
    }
    /// True once a Photos/Documents scan has finished and none is running: only then is a
    /// catalog video with no match known to have no local copy.
    var isSettled: Bool { hasCompletedReconciliation && reconciliationTask == nil && pendingItems.isEmpty }
    private var pendingItems: [String: CatalogMediaItem] = [:]
    private var knownItems: [CatalogMediaItem] = []
    private var importsSubscription: AnyCancellable?
    private var importedIdentifiers: [String] = []

    private struct Match: Codable {
        let item: CatalogMediaItem
        let copy: CatalogVerifiedLocalCopy
        let photos: Bool
        /// The Photos asset whose original matched (receipts written before this field existed
        /// are backfilled on the next reconciliation).
        var assetIdentifier: String?
    }
    private struct Original: Decodable {
        let sha256: String
        let byteSize: Int64
        let originalSHA256: String
        let originalByteSize: Int64
    }
    private struct Candidate {
        let url: URL
        let photos: Bool
        var assetIdentifier: String?
    }
    private var matches: [String: Match] = [:]
    private var tasks: [String: Task<URL?, Never>] = [:]
    private let receiptURL: URL
    private let verifier: CatalogLocalCopyVerifier
    private let originals: [Original]

    private init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ExistingVideos", isDirectory: true)
        receiptURL = directory.appendingPathComponent("matches.json")
        verifier = CatalogLocalCopyVerifier(cacheURL: directory.appendingPathComponent("fingerprints.json"))
        matches = (try? JSONDecoder().decode([String: Match].self, from: Data(contentsOf: receiptURL))) ?? [:]
        originals = Bundle.main.url(forResource: "CatalogOriginalFingerprints", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([Original].self, from: $0) } ?? []
        refreshAvailability()
        publishAliases()
        importedIdentifiers = UserDefaults.standard.stringArray(forKey: "savedVideoIdentifiers") ?? []
        importsSubscription = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self else { return }
                let current = UserDefaults.standard.stringArray(forKey: "savedVideoIdentifiers") ?? []
                guard current != self.importedIdentifiers else { return }
                self.importedIdentifiers = current
                self.reconcile(self.knownItems)
            }
    }

    private func key(_ item: CatalogMediaItem) -> String { "\(item.sha256):\(item.byteSize)" }
    private var photosAuthorized: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        return status == .authorized || status == .limited
    }
    func localURL(for item: CatalogMediaItem) -> URL? {
        guard let match = matches[key(item)], match.copy.isAvailable,
              !match.photos || photosAuthorized else { return nil }
        return match.copy.url
    }
    var availableItems: [CatalogMediaItem] { matches.values.filter { localURL(for: $0.item) != nil }.map(\.item) }
    func state(for item: CatalogMediaItem) -> CheckState? { checks[key(item)] }

    /// Photos videos in the Videos tab that are verified copies of catalog mixes: their moments
    /// and resume positions use the catalog ID, which the Mac and other devices share.
    private func publishAliases() {
        var aliases: [String: String] = [:]
        for match in matches.values {
            if let asset = match.assetIdentifier { aliases[asset] = match.item.libraryID }
        }
        MomentsMediaIdentity.setAliases(aliases, source: "ios-photos")
    }

    private func backfillAssetIdentifiers(from candidates: [Candidate]) {
        var changed = false
        for (key, match) in matches where match.photos && match.assetIdentifier == nil {
            guard let source = candidates.first(where: {
                $0.photos && $0.url.standardizedFileURL.resolvingSymlinksInPath() == match.copy.url
            }) else { continue }
            matches[key]?.assetIdentifier = source.assetIdentifier
            changed = true
        }
        guard changed else { return }
        try? JSONEncoder().encode(matches).write(to: receiptURL, options: .atomic)
        publishAliases()
    }

    func refreshAvailability() {
        matches = matches.filter { $0.value.copy.isAvailable && (!$0.value.photos || photosAuthorized) }
        checks = checks.filter { $0.value != .found || matches[$0.key] != nil }
        revision += 1
    }

    /// Reconcile metadata and already accessible files; this never starts a save.
    /// A catalog update arriving during a scan is queued, not discarded.
    func reconcile(_ items: [CatalogMediaItem]) {
        knownItems = items
        refreshAvailability()
        // Every foreground refreshes the catalog and lands here. Re-scanning asks Photos for
        // each imported video (up to 5 s apiece), so skip it when nothing it depends on changed
        // and every video already has a definite answer.
        let signature = reconcileSignature(items)
        requestedSignature = signature
        let videos = items.filter { $0.kind == .video }
        let settled = videos.allSatisfy { checks[key($0)] == .found || checks[key($0)] == .notFound }
        if reconciliationTask == nil, signature == reconciledSignature, settled { return }
        for item in videos { pendingItems[key(item)] = item }
        guard reconciliationTask == nil else { return }
        reconciliationTask = Task {
            while !pendingItems.isEmpty {
                let batch = Array(pendingItems.values)
                pendingItems.removeAll()
                let candidates = await candidates()
                backfillAssetIdentifiers(from: candidates)
                for item in batch { _ = await check(item, candidates: candidates) }
            }
            hasCompletedReconciliation = true
            reconciledSignature = requestedSignature
            reconciliationTask = nil
        }
    }

    @discardableResult func check(_ item: CatalogMediaItem) async -> URL? {
        if let url = localURL(for: item) { return url }
        return await check(item, candidates: nil)
    }

    private func check(_ item: CatalogMediaItem, candidates supplied: [Candidate]?) async -> URL? {
        guard item.kind == .video else { return nil }
        let identity = key(item)
        if let url = localURL(for: item) { checks[identity] = .found; return url }
        if let task = tasks[identity] { return await task.value }
        checks[identity] = .checking
        let task = Task<URL?, Never> {
            let candidates: [Candidate]
            if let supplied { candidates = supplied } else { candidates = await self.candidates() }
            var expected: Set<CatalogFileFingerprint> = [.init(sha256: item.sha256, byteSize: item.byteSize)]
            for source in originals where source.sha256 == item.sha256 && source.byteSize == item.byteSize {
                expected.insert(.init(sha256: source.originalSHA256, byteSize: source.originalByteSize))
            }
            do {
                guard let copy = try await verifier.match(candidates: candidates.map(\.url), fingerprints: expected) else {
                    checks[identity] = .notFound
                    return nil
                }
                let source = candidates.first { $0.photos && $0.url.standardizedFileURL.resolvingSymlinksInPath() == copy.url }
                matches[identity] = Match(item: item, copy: copy, photos: source != nil, assetIdentifier: source?.assetIdentifier)
                publishAliases()
                try? FileManager.default.createDirectory(at: receiptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? JSONEncoder().encode(matches).write(to: receiptURL, options: .atomic)
                checks[identity] = .found
                revision += 1
                return copy.url
            } catch {
                checks[identity] = .unavailable
                return nil
            }
        }
        tasks[identity] = task
        let url = await task.value
        tasks.removeValue(forKey: identity)
        return url
    }

    private func candidates() async -> [Candidate] {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let files = await Task.detached(priority: .utility) {
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
            let enumerator = FileManager.default.enumerator(at: documents, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants])
            var urls: [URL] = []
            while let url = enumerator?.nextObject() as? URL {
                guard ["mp4", "mov", "m4v", "mpeg-4"].contains(url.pathExtension.lowercased()),
                      let attributes = try? url.resourceValues(forKeys: Set(keys)),
                      attributes.isRegularFile == true, attributes.isSymbolicLink != true else { continue }
                urls.append(url)
            }
            return urls
        }.value
        var result = files.map { Candidate(url: $0, photos: false) }
        // Only videos previously imported into Cue; do not inspect unrelated Photos.
        // Network access stays disabled, so an iCloud-only asset is not called saved.
        if photosAuthorized {
            let identifiers = UserDefaults.standard.stringArray(forKey: "savedVideoIdentifiers") ?? []
            let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
            // Probe imported local assets concurrently: one stalled Photos request
            // costs at most five seconds for the scan, rather than five per video.
            let localCandidates = await withTaskGroup(of: Candidate?.self, returning: [Candidate].self) { group in
                for index in 0..<assets.count {
                    let asset = assets.object(at: index)
                    guard asset.mediaType == .video else { continue }
                    group.addTask {
                        guard let url = await PhotosVideoURLRequest.load(asset, networkAllowed: false, timeout: 5),
                              url.isFileURL else { return nil }
                        return Candidate(url: url, photos: true, assetIdentifier: asset.localIdentifier)
                    }
                }
                var found: [Candidate] = []
                for await candidate in group { if let candidate { found.append(candidate) } }
                return found
            }
            result.append(contentsOf: localCandidates)
        }
        return result
    }
}
