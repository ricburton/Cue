import AVFoundation
import Combine
import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Bounded, in-memory diagnostics for the existing opt-in Simulator probe only.
/// Events use system uptime. URLSession's Date metrics are projected onto the
/// trace's wall-clock origin and labelled separately; no URL or header is logged.
nonisolated final class CatalogTransferDiagnostics: @unchecked Sendable {
    static let shared = CatalogTransferDiagnostics()
    static let isEnabled: Bool = {
        #if DEBUG && targetEnvironment(simulator)
        return !(ProcessInfo.processInfo.environment["CUE_MEDIA_PROBE"] ?? "").isEmpty
        #else
        return false
        #endif
    }()
    private let lock = NSLock()
    private let originUptime = ProcessInfo.processInfo.systemUptime
    private let originDate = Date()
    private let maximumEvents = 4_096
    private var events: [[String: Any]] = []
    private var droppedEvents = 0
    private var lastEmission: [String: TimeInterval] = [:]

    func record(_ name: String, _ fields: @autoclosure () -> [String: Any] = [:], minimumInterval: TimeInterval = 0) {
        guard Self.isEnabled else { return }
        let time = ProcessInfo.processInfo.systemUptime - originUptime
        lock.lock()
        defer { lock.unlock() }
        if minimumInterval > 0, let last = lastEmission[name], time - last < minimumInterval { return }
        lastEmission[name] = time
        guard events.count < maximumEvents else { droppedEvents += 1; return }
        var event = fields()
        event["event"] = name
        event["t"] = time
        events.append(event)
    }

    func metricOffset(_ date: Date) -> TimeInterval { date.timeIntervalSince(originDate) }

    func snapshot() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return ["schemaVersion": 1, "enabled": Self.isEnabled,
                "eventClock": "monotonic systemUptime seconds since trace initialization",
                "taskMetricsClock": "URLSession Date timestamps relative to trace wall-clock initialization",
                "maximumEvents": maximumEvents, "droppedEvents": droppedEvents, "events": events]
    }
}

/// A saved file lives in Application Support, not an OS-purgeable cache.
nonisolated struct CatalogDownloadState: Equatable, Sendable {
    enum Phase: String, Sendable { case saving, verifying, saved, failed }
    var phase: Phase
    var downloadedBytes: Int64
    var totalBytes: Int64
    var errorMessage: String?
    var progress: Double { totalBytes > 0 ? min(1, Double(downloadedBytes) / Double(totalBytes)) : 0 }
}

@MainActor
final class CatalogMediaTransfer: ObservableObject {
    static let shared = CatalogMediaTransfer()
    nonisolated static let sessionIdentifier = "app.cue.catalog.offline.v1"
    @Published private(set) var states: [String: CatalogDownloadState] = [:]
    @Published private(set) var statesBySHA: [String: CatalogDownloadState] = [:]
    @Published private(set) var registeredItems: [CatalogMediaItem] = []
    @Published private(set) var savedItems: [CatalogMediaItem] = []
    @Published private(set) var hasRestoredSavedInventory = false
    private let core: CatalogTransferCore
    private let consultExistingCopies: Bool
    private var downloadedItems: [CatalogMediaItem] = []
    /// Verified saved files by "sha256:byteSize", delivered on main just before each state publish.
    private var savedFileURLs: [String: URL] = [:]
    private var localCopiesSubscription: AnyCancellable?

    private func publishAvailableItems() {
        let existing = consultExistingCopies ? CatalogLocalVideos.shared.availableItems : []
        let saved = downloadedItems + existing.filter { item in
            !downloadedItems.contains { $0.id == item.id && $0.hasSameContent(as: item) }
        }
        // Reassigning an equal list still re-runs catalog reconciliation and redraws the library.
        if saved != savedItems { savedItems = saved }
        core.setExistingLocalCopies(existing)
    }

    private init(rootURL: URL? = nil, configuration: URLSessionConfiguration? = nil) {
        let root = rootURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OfflineMedia", isDirectory: true)
        consultExistingCopies = rootURL == nil
        core = CatalogTransferCore(rootURL: root, configuration: configuration, deferVideoRestoration: rootURL == nil)
        core.onRestoredSavedInventory = { [weak self] in
            // Core invokes this only after onChange has queued savedItems delivery.
            DispatchQueue.main.async { self?.hasRestoredSavedInventory = true }
        }
        core.onContentStatesChange = { [weak self] states in
            DispatchQueue.main.async {
                if self?.statesBySHA != states { self?.statesBySHA = states }
                CatalogTransferDiagnostics.shared.record("publish.contentApplied", ["records": states.count], minimumInterval: 0.25)
            }
        }
        core.onSavedFiles = { [weak self] files in
            DispatchQueue.main.async { self?.savedFileURLs = files }
        }
        core.onChange = { [weak self] states, items, saved in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.states != states { self.states = states }
                if self.registeredItems != items { self.registeredItems = items }
                self.downloadedItems = saved
                self.publishAvailableItems()
                CatalogTransferDiagnostics.shared.record("publish.applied", ["items": items.count, "savedItems": saved.count], minimumInterval: 0.25)
            }
        }
        if consultExistingCopies {
            localCopiesSubscription = CatalogLocalVideos.shared.$revision.sink { [weak self] _ in
                // Published values are delivered before assignment; matches themselves
                // are updated before revision is sent.
                self?.publishAvailableItems()
            }
        }
        core.restore()
        if consultExistingCopies {
            Task {
                for item in core.restoringVideoItems {
                    _ = await CatalogLocalVideos.shared.check(item)
                }
                publishAvailableItems()
                core.finishLocalDiscovery()
            }
        }
    }

    #if CATALOG_TRANSFER_TESTING
    static func testing(rootURL: URL) -> CatalogMediaTransfer {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 30
        return CatalogMediaTransfer(rootURL: rootURL, configuration: configuration)
    }
    #endif

    /// Removes this app's saved copy (never a Photos original). False while it is playing.
    func removeSaved(_ item: CatalogMediaItem) async -> Bool {
        await withCheckedContinuation { continuation in
            core.removeSaved(item) { continuation.resume(returning: $0) }
        }
    }

    /// Whether the saved copy is this app's download (removable), not a matched original.
    func isDownloaded(_ item: CatalogMediaItem) -> Bool {
        downloadedItems.contains { $0.hasSameContent(as: item) }
    }

    /// Bytes used by this app's saved downloads.
    var downloadedBytes: Int64 { downloadedItems.reduce(0) { $0 + $1.byteSize } }

    /// Starts durable saving on the first tap, even if the caller never starts the player.
    func startSaving(_ item: CatalogMediaItem) {
        guard !consultExistingCopies || CatalogLocalVideos.shared.localURL(for: item) == nil else { return }
        // A local original may have been removed since the last foreground event.
        if consultExistingCopies { publishAvailableItems() }
        core.startSaving(item)
    }

    func localURL(for item: CatalogMediaItem) -> URL? {
        // Once the saved inventory is restored, answer from the published copy: a queue.sync
        // into the core would wait behind the player's range reads and progress writes.
        let saved: URL?
        if hasRestoredSavedInventory {
            saved = savedFileURLs["\(item.sha256):\(item.byteSize)"].flatMap { url in
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                return size == item.byteSize ? url : nil
            }
        } else {
            saved = core.localURL(for: item)
        }
        return saved ?? (consultExistingCopies ? CatalogLocalVideos.shared.localURL(for: item) : nil)
    }

    /// Stable catalog IDs can name several versions; presentation follows exact content.
    func state(for item: CatalogMediaItem) -> CatalogDownloadState? {
        guard let state = statesBySHA[item.sha256], state.totalBytes == item.byteSize else { return nil }
        return state
    }

    /// Both AVFoundation and offline saving consume the same downloaded range files.
    func playerItem(for item: CatalogMediaItem) -> AVPlayerItem {
        CatalogTransferDiagnostics.shared.record("playerItem.request", ["itemID": item.id])
        startSaving(item)
        if let url = localURL(for: item) {
            CatalogTransferDiagnostics.shared.record("playerItem.local", ["itemID": item.id])
            return AVPlayerItem(url: url)
        }
        let loader = CatalogResourceLoader(item: item, core: core)
        var url = URLComponents()
        url.scheme = "cue-offline"
        url.host = item.sha256
        url.path = "/media.\(item.fileExtension)"
        let asset = AVURLAsset(url: url.url!)
        asset.resourceLoader.setDelegate(loader, queue: core.queue)
        CatalogTransferDiagnostics.shared.record("playerItem.resourceLoader", ["itemID": item.id])
        return CatalogPlayerItem(asset: asset, loader: loader)
    }

    func handleBackgroundEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Self.sessionIdentifier else { completionHandler(); return }
        core.setBackgroundCompletion(completionHandler)
    }
}

/// Retains the weak AVAssetResourceLoader delegate for precisely the player's lifetime.
private final class CatalogPlayerItem: AVPlayerItem {
    private let catalogLoader: CatalogResourceLoader
    init(asset: AVAsset, loader: CatalogResourceLoader) {
        catalogLoader = loader
        super.init(asset: asset, automaticallyLoadedAssetKeys: nil)
    }
}

nonisolated struct CatalogByteRange: Equatable, Sendable {
    let start: Int64
    let end: Int64 // Inclusive.
    var count: Int64 { end - start + 1 }
    static let firstSize: Int64 = 1_048_576
    static let chunkSize: Int64 = 4_194_304

    static func count(for size: Int64) -> Int {
        guard size > firstSize else { return size > 0 ? 1 : 0 }
        return 1 + Int((size - firstSize + chunkSize - 1) / chunkSize)
    }
    static func index(at offset: Int64) -> Int {
        offset < firstSize ? 0 : 1 + Int((offset - firstSize) / chunkSize)
    }
    static func range(_ index: Int, size: Int64) -> Self {
        let start = index == 0 ? 0 : firstSize + Int64(index - 1) * chunkSize
        return Self(start: start, end: min(size - 1, start + (index == 0 ? firstSize : chunkSize) - 1))
    }
    func validate(_ response: HTTPURLResponse, size: Int64) throws {
        if response.statusCode == 412 {
            throw CatalogTransferError.validatorChanged("The server rejected the media validator (HTTP 412). Tap Retry to check the current copy.")
        }
        guard response.statusCode == 206 else {
            throw CatalogTransferError.response("The server did not return the requested media range (HTTP \(response.statusCode)).", retryable: response.statusCode == 429 || response.statusCode >= 500)
        }
        let expected = "bytes \(start)-\(end)/\(size)"
        guard response.value(forHTTPHeaderField: "Content-Range")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == expected else {
            throw CatalogTransferError.response("The server returned a different media range or file size. Refresh the catalog and retry.", retryable: false)
        }
        if let encoding = response.value(forHTTPHeaderField: "Content-Encoding"), encoding.lowercased() != "identity" {
            throw CatalogTransferError.response("The server compressed a byte-range response. This media cannot be saved safely.", retryable: false)
        }
        if let length = response.value(forHTTPHeaderField: "Content-Length"), Int64(length) != count {
            throw CatalogTransferError.response("The server returned an unexpected range length.", retryable: false)
        }
    }
}

nonisolated enum CatalogTransferError: LocalizedError {
    case response(String, retryable: Bool)
    case validatorChanged(String)
    case invalidItem
    case checksum
    case diskFull
    case incomplete
    var errorDescription: String? {
        switch self {
        case .response(let text, _), .validatorChanged(let text): return text
        case .invalidItem: return "This catalog item has invalid download metadata."
        case .checksum: return "The downloaded file did not match its checksum. Tap Retry to download a fresh copy."
        case .diskFull: return "There is not enough storage to save this media. Free some space, then tap Retry."
        case .incomplete: return "The downloaded range was incomplete."
        }
    }
}

/// All mutable transfer, file, and resource-loader state is confined to `queue`.
/// A background URLSession transfers each range out of process. iOS may delay
/// continuation tasks while suspended, and force-quitting prevents relaunch.
/// Completed ranges survive both interruption and relaunch; at most an unfinished
/// 4 MiB range per active task needs retransmitting. No second whole-file request.
nonisolated final class CatalogTransferCore: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "app.cue.catalog.transfer", qos: .userInitiated)
    var onChange: (([String: CatalogDownloadState], [CatalogMediaItem], [CatalogMediaItem]) -> Void)?
    var onContentStatesChange: (([String: CatalogDownloadState]) -> Void)?
    var onRestoredSavedInventory: (() -> Void)?
    var onSavedFiles: (([String: URL]) -> Void)?
    #if CATALOG_TRANSFER_TESTING
    // Tests may hold restoration while a source URL changes, then deliver real tasks
    // through precisely the same adoption body used by URLSession in production.
    var testingGetAllTasks: ((@escaping @Sendable ([URLSessionTask]) -> Void) -> Void)?
    var testingActiveJobCount: Int { sync { jobs.count } }
    func testingRetainLoader(for item: CatalogMediaItem) -> AnyObject { CatalogResourceLoader(item: item, core: self) }
    #endif
    private let rootURL: URL
    private let configuration: URLSessionConfiguration
    private let specificKey = DispatchSpecificKey<Bool>()
    private var records: [String: Record] = [:]
    private var itemsByID: [String: CatalogMediaItem] = [:]
    private var existingLocalCopies = Set<String>()
    private var awaitingLocalDiscovery: Bool
    var restoringVideoItems: [CatalogMediaItem] {
        sync { records.values.filter { !$0.saved && $0.item.kind == .video }.map(\.item) }
    }
    func finishLocalDiscovery() {
        queue.async { self.awaitingLocalDiscovery = false; self.pump(); self.publish() }
    }
    private func awaitingDiscovery(_ record: Record) -> Bool {
        awaitingLocalDiscovery && record.item.kind == .video
    }

    func setExistingLocalCopies(_ items: [CatalogMediaItem]) {
        let identities = Set(items.map { "\($0.sha256):\($0.byteSize)" })
        queue.async {
            guard identities != self.existingLocalCopies else { return }
            self.existingLocalCopies = identities
            self.suspendRedundantJobs()
            self.pump()
            self.publish()
        }
    }

    private func usesExistingCopy(_ record: Record) -> Bool {
        existingLocalCopies.contains("\(record.item.sha256):\(record.item.byteSize)") &&
        !loaders.values.contains { $0.value?.item.hasSameContent(as: record.item) == true }
    }

    private func suspendRedundantJobs() {
        for (id, job) in jobs {
            guard let record = records[job.key], usesExistingCopy(record) else { continue }
            settle(id)
            job.task.cancel()
        }
    }
    private var jobs: [Int: Job] = [:]
    private var priorities: [String: [Int]] = [:]
    private var retryAfter: [String: Date] = [:]
    private var notices: [String: String] = [:]
    private var attempts: [String: Int] = [:]
    private var loaders: [UUID: WeakLoader] = [:]
    private var restored = false
    private var restoring = false
    private var hasFinishedInitialRestorePump = false
    private var didReportRestoredInventory = false
    private var backgroundCompletion: (() -> Void)?
    private var backgroundEventsFinished = false
    private var storageError: Error?
    private var rejectedItems: [String: String] = [:]
    private var settledTasks: Set<Int> = []
    private var diagnosticResumeDates: [Int: Date] = [:]
    private var verifying: Set<String> = []
    private let validationQueue = DispatchQueue(label: "app.cue.catalog.validation", qos: .utility)
    private let maximumConcurrentTasks = 3

    private struct Record: Codable {
        var item: CatalogMediaItem
        var completed: Set<Int> = []
        var saved = false
        var etag: String?
        var failure: String?
        var resetETagOnRetry: Bool?
        var diskExtension: String?
    }
    private struct Job {
        let key: String
        let index: Int
        var bytes: Int64 = 0
        var responseChecked = false
        var diagnosticProgressReported = false
        let task: URLSessionDownloadTask
    }
    private struct WeakLoader { weak var value: CatalogResourceLoader? }
    private var storedSession: URLSession?
    private var session: URLSession {
        if let storedSession { return storedSession }
        CatalogTransferDiagnostics.shared.record("session.create.start")
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
        storedSession = session
        CatalogTransferDiagnostics.shared.record("session.create.end")
        return session
    }

    init(rootURL: URL, configuration: URLSessionConfiguration? = nil, deferVideoRestoration: Bool = false) {
        self.rootURL = rootURL
        awaitingLocalDiscovery = deferVideoRestoration
        if let configuration { self.configuration = configuration }
        else {
            #if os(macOS)
            // Mac apps aren't suspended, and nsurlsessiond treats a background session of an app
            // that isn't frontmost as discretionary, deferring the ranges playback is waiting on.
            // An in-process session keeps the same ranged, resumable, verified transfer.
            let config = URLSessionConfiguration.default
            #else
            let config = URLSessionConfiguration.background(withIdentifier: CatalogMediaTransfer.sessionIdentifier)
            config.isDiscretionary = false
            config.sessionSendsLaunchEvents = true
            #endif
            config.waitsForConnectivity = true
            config.allowsCellularAccess = true
            config.allowsExpensiveNetworkAccess = true
            config.allowsConstrainedNetworkAccess = true
            config.httpMaximumConnectionsPerHost = 3
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 7 * 24 * 60 * 60
            self.configuration = config
        }
        super.init()
        CatalogTransferDiagnostics.shared.record("core.initialize.start")
        queue.setSpecific(key: specificKey, value: true)
        do {
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            var root = rootURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try root.setResourceValues(values)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: root.path)
            #endif
            loadRecords()
        } catch { storageError = error }
        CatalogTransferDiagnostics.shared.record("core.initialize.end", ["records": records.count, "storageError": storageError != nil])
    }

    func restore() {
        queue.async { self.restoreIfNeeded(); self.publish() }
    }

    /// Deletes a saved (or partly saved) copy to free space. Refused while a player is
    /// reading it; the catalog entry stays, so it can be streamed or saved again later.
    func removeSaved(_ item: CatalogMediaItem, completion: @escaping @Sendable (Bool) -> Void) {
        queue.async {
            let key = item.sha256
            guard let record = self.records[key], record.item.byteSize == item.byteSize,
                  !self.loaders.values.contains(where: { $0.value?.item.hasSameContent(as: item) == true }) else {
                completion(false)
                return
            }
            for (identifier, job) in self.jobs where job.key == key {
                self.settle(identifier)
                job.task.cancel()
            }
            self.priorities.removeValue(forKey: key)
            self.notices.removeValue(forKey: key)
            self.retryAfter = self.retryAfter.filter { !$0.key.hasPrefix(key + ":") }
            self.attempts = self.attempts.filter { !$0.key.hasPrefix(key + ":") }
            for url in [self.finalURL(record), self.partURL(record), self.stateURL(key)] {
                try? FileManager.default.removeItem(at: url)
            }
            self.records.removeValue(forKey: key)
            self.publish()
            completion(true)
        }
    }

    func setBackgroundCompletion(_ completion: @escaping () -> Void) {
        queue.async {
            self.backgroundCompletion = completion
            self.restoreIfNeeded()
            if self.backgroundEventsFinished { self.completeBackgroundEvents() }
        }
    }

    func startSaving(_ item: CatalogMediaItem) {
        CatalogTransferDiagnostics.shared.record("save.request", ["itemID": item.id])
        queue.async {
            CatalogTransferDiagnostics.shared.record("save.queueEntered", ["itemID": item.id])
            self.itemsByID[item.id] = item
            do {
                try self.validate(item)
            } catch {
                // A bad new catalog entry can claim an existing SHA with a different
                // size. Reject that entry without failing verified content or its loaders.
                self.rejectedItems[item.id] = error.localizedDescription
                self.publish()
                return
            }
            self.rejectedItems.removeValue(forKey: item.id)
            do {
                if var record = self.records[item.sha256] {
                    // Immutable identity preserves verified ranges even if the publisher
                    // moves the same bytes to a new CDN URL. Validators are origin-specific.
                    record.diskExtension = record.diskExtension ?? record.item.fileExtension
                    if record.item.url != item.url {
                        record.etag = nil
                        record.resetETagOnRetry = nil
                        // A superseded signed/CDN URL may fail while replacement tasks
                        // are already running. Retire its unfinished jobs before retrying
                        // so a late 403 cannot poison the refreshed source.
                        for (identifier, job) in self.jobs.filter({ $0.value.key == item.sha256 }) {
                            self.settle(identifier)
                            job.task.cancel()
                        }
                        self.retryAfter = self.retryAfter.filter { !$0.key.hasPrefix(item.sha256 + ":") }
                        self.attempts = self.attempts.filter { !$0.key.hasPrefix(item.sha256 + ":") }
                    }
                    record.item = item
                    self.records[item.sha256] = record
                    try self.persist(record)
                    if record.failure != nil {
                        try self.checkStorage(needed: item.byteSize - self.completedBytes(record))
                        // A publisher may replace an HTTP representation with identical
                        // catalog bytes and a new validator. Only an explicit retry of a
                        // validator failure discards it; retained ranges still face final SHA.
                        if record.resetETagOnRetry == true { record.etag = nil }
                        record.resetETagOnRetry = nil
                        record.failure = nil
                        self.records[item.sha256] = record
                        self.attempts = self.attempts.filter { !$0.key.hasPrefix(item.sha256 + ":") }
                        self.retryAfter = self.retryAfter.filter { !$0.key.hasPrefix(item.sha256 + ":") }
                        try self.persist(record)
                    }
                } else {
                    if let storageError = self.storageError { throw storageError }
                    try self.checkStorage(needed: item.byteSize)
                    let record = Record(item: item)
                    try self.createPart(record)
                    self.records[item.sha256] = record
                    try self.persist(record)
                }
                self.prioritize(item.sha256, index: 0)
                self.restoreIfNeeded()
                self.pump()
            } catch {
                self.fail(item.sha256, error: error, item: item)
            }
            self.publish()
        }
    }

    func localURL(for item: CatalogMediaItem) -> URL? {
        sync {
            guard let record = records[item.sha256], record.saved,
                  record.item.byteSize == item.byteSize,
                  validFile(finalURL(record), size: item.byteSize) else { return nil }
            return finalURL(record)
        }
    }

    private func sync<T>(_ operation: () -> T) -> T {
        if DispatchQueue.getSpecific(key: specificKey) == true { return operation() }
        return queue.sync(execute: operation)
    }

    private func validate(_ item: CatalogMediaItem) throws {
        var allowedURL = item.url.scheme == "https"
        #if CATALOG_TRANSFER_TESTING || (DEBUG && targetEnvironment(simulator))
        allowedURL = allowedURL || (item.url.scheme == "http" && ["127.0.0.1", "localhost", "[::1]"].contains(item.url.host ?? ""))
        #endif
        guard item.byteSize > 0, item.byteSize <= 16_000_000_000_000,
              item.sha256.count == 64, item.sha256.allSatisfy({ "0123456789abcdef".contains($0) }),
              !item.fileExtension.isEmpty, item.fileExtension.count < 12,
              item.fileExtension.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              allowedURL
        else { throw CatalogTransferError.invalidItem }
        if let record = records[item.sha256], record.item.byteSize != item.byteSize { throw CatalogTransferError.invalidItem }
    }

    private func stateURL(_ key: String) -> URL { rootURL.appendingPathComponent(key + ".json") }
    private func partURL(_ record: Record) -> URL { rootURL.appendingPathComponent(record.item.sha256 + ".part") }
    private func finalURL(_ record: Record) -> URL { rootURL.appendingPathComponent(record.item.sha256 + "." + (record.diskExtension ?? record.item.fileExtension)) }
    private func validFile(_ url: URL, size: Int64) -> Bool {
        let value = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        return value?.int64Value == size
    }
    private func createPart(_ record: Record) throws {
        let url = partURL(record)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CatalogTransferError.diskFull }
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
            #endif
        }
    }
    private func persist(_ record: Record) throws {
        CatalogTransferDiagnostics.shared.record("record.persist.start", ["itemID": record.item.id, "completedRanges": record.completed.count])
        var succeeded = false
        defer { CatalogTransferDiagnostics.shared.record("record.persist.end", ["itemID": record.item.id, "success": succeeded]) }
        let data = try JSONEncoder().encode(record)
        try data.write(to: stateURL(record.item.sha256), options: .atomic)
        succeeded = true
    }
    private func loadRecords() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) else { return }
        for url in files where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url), var record = try? JSONDecoder().decode(Record.self, from: data),
                  (try? validate(record.item)) != nil, url.deletingPathExtension().lastPathComponent == record.item.sha256 else { continue }
            let count = CatalogByteRange.count(for: record.item.byteSize)
            record.completed = record.completed.filter { $0 >= 0 && $0 < count }
            if record.saved && !validFile(finalURL(record), size: record.item.byteSize) {
                record.saved = false
                record.completed.removeAll()
                record.failure = "The saved file is missing or incomplete. Tap Retry to save it again."
            }
            if !record.saved {
                // A crash after atomic rename but before receipt persistence is recovered by
                // verifying the final file again, never by trusting the filename alone.
                if validFile(finalURL(record), size: record.item.byteSize), !FileManager.default.fileExists(atPath: partURL(record).path) {
                    try? FileManager.default.moveItem(at: finalURL(record), to: partURL(record))
                }
                let fileSize = (try? FileManager.default.attributesOfItem(atPath: partURL(record).path)[.size] as? NSNumber)?.int64Value ?? 0
                record.completed = record.completed.filter { CatalogByteRange.range($0, size: record.item.byteSize).end < fileSize }
            }
            records[record.item.sha256] = record
            itemsByID[record.item.id] = record.item
        }
    }
    private func restoreIfNeeded() {
        guard !restored, !restoring else { return }
        restoring = true
        CatalogTransferDiagnostics.shared.record("restore.getAllTasks.request")
        let completion: @Sendable ([URLSessionTask]) -> Void = { tasks in
            CatalogTransferDiagnostics.shared.record("restore.getAllTasks.callback", ["taskCount": tasks.count])
            self.queue.async {
                CatalogTransferDiagnostics.shared.record("restore.queueEntered", ["taskCount": tasks.count])
                for task in tasks {
                    guard !self.settledTasks.contains(task.taskIdentifier), task.state != .completed, task.state != .canceling else { continue }
                    guard let download = task as? URLSessionDownloadTask, let description = task.taskDescription,
                          let (key, index) = Self.decodeJob(description), let record = self.records[key],
                          !record.saved, record.failure == nil, !self.usesExistingCopy(record), !self.awaitingDiscovery(record), !record.completed.contains(index),
                          index >= 0, index < CatalogByteRange.count(for: record.item.byteSize) else {
                        // Discovery may cancel a restored job before its delegate
                        // callback arrives. Never adopt that cancellation as new work.
                        self.settle(task.taskIdentifier)
                        task.cancel()
                        continue
                    }
                    guard self.matchesSource(task, record: record) else { self.rejectObsoleteTask(task); continue }
                    if self.jobs[task.taskIdentifier] != nil { continue }
                    if self.jobs.values.contains(where: { $0.key == key && $0.index == index }) { task.cancel(); continue }
                    self.jobs[task.taskIdentifier] = Job(key: key, index: index, task: download)
                    CatalogTransferDiagnostics.shared.record("task.adopted", ["taskID": task.taskIdentifier, "range": index, "state": task.state.rawValue])
                    if task.state == .suspended {
                        if CatalogTransferDiagnostics.isEnabled && self.diagnosticResumeDates.count < 4_096 { self.diagnosticResumeDates[task.taskIdentifier] = Date() }
                        CatalogTransferDiagnostics.shared.record("task.resume", ["taskID": task.taskIdentifier, "range": index, "restored": true])
                        task.resume()
                    }
                }
                self.restored = true
                self.restoring = false
                CatalogTransferDiagnostics.shared.record("restore.ready", ["activeTasks": self.jobs.count])
                self.pump()
                self.hasFinishedInitialRestorePump = true
                self.publish()
            }
        }
        #if CATALOG_TRANSFER_TESTING
        if let testingGetAllTasks { testingGetAllTasks(completion); return }
        #endif
        session.getAllTasks(completionHandler: completion)
    }
    private static func decodeJob(_ text: String) -> (String, Int)? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let index = Int(parts[1]) else { return nil }
        return (String(parts[0]), index)
    }
    private func checkStorage(needed: Int64) throws {
        CatalogTransferDiagnostics.shared.record("storage.check.start", ["bytesNeeded": needed])
        defer { CatalogTransferDiagnostics.shared.record("storage.check.end") }
        let available = try rootURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let available, available < needed + 16_777_216 { throw CatalogTransferError.diskFull }
    }
    private func prioritize(_ key: String, index: Int) {
        priorities[key, default: []].removeAll { $0 == index }
        priorities[key, default: []].insert(index, at: 0)
        for job in jobs.values where job.key == key && job.index == index { job.task.priority = URLSessionTask.highPriority }
    }
    private func nextRange(_ record: Record) -> Int? {
        let key = record.item.sha256
        let count = CatalogByteRange.count(for: record.item.byteSize)
        let active = Set(jobs.values.filter { $0.key == key }.map(\.index))
        func available(_ index: Int) -> Bool {
            index >= 0 && index < count && !record.completed.contains(index) && !active.contains(index)
                && (retryAfter["\(key):\(index)"] ?? .distantPast) <= Date()
        }
        if let priority = priorities[key]?.first(where: available) { return priority }
        // First make the header range durable, then the following metadata/media
        // range. Speculative bulk bodies would compete with these startup bytes.
        // Explicit resource-loader demand above can still request a distant seek.
        // This depends only on durable progress, so saving continues without a player
        // and restored transfers with both starter ranges use normal concurrency.
        if let starter = (0..<min(2, count)).first(where: { !record.completed.contains($0) }) {
            return available(starter) ? starter : nil
        }
        return (0..<count).first(where: available)
    }
    private func pump() {
        guard restored else { return }
        for record in Array(records.values) where !record.saved && record.failure == nil {
            if record.completed.count == CatalogByteRange.count(for: record.item.byteSize) {
                finishFile(record.item.sha256)
            }
        }
        while jobs.count < maximumConcurrentTasks {
            // During discovery, only ranges a player is waiting on may start (no background saves yet).
            let candidates = records.values.filter {
                !$0.saved && $0.failure == nil && !usesExistingCopy($0) && nextRange($0) != nil &&
                (!awaitingDiscovery($0) || !(priorities[$0.item.sha256] ?? []).isEmpty)
            }
            guard let record = candidates.min(by: { left, right in
                let leftPriority = !(priorities[left.item.sha256] ?? []).isEmpty
                let rightPriority = !(priorities[right.item.sha256] ?? []).isEmpty
                if leftPriority != rightPriority { return leftPriority }
                let leftActive = jobs.values.filter { $0.key == left.item.sha256 }.count
                let rightActive = jobs.values.filter { $0.key == right.item.sha256 }.count
                return leftActive == rightActive ? left.item.id < right.item.id : leftActive < rightActive
            }), let index = nextRange(record) else { break }
            let range = CatalogByteRange.range(index, size: record.item.byteSize)
            var request = URLRequest(url: record.item.url)
            request.setValue("bytes=\(range.start)-\(range.end)", forHTTPHeaderField: "Range")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if let etag = record.etag, !etag.hasPrefix("W/") { request.setValue(etag, forHTTPHeaderField: "If-Match") }
            let task = session.downloadTask(with: request)
            CatalogTransferDiagnostics.shared.record("task.created", ["itemID": record.item.id, "taskID": task.taskIdentifier,
                "range": index, "start": range.start, "end": range.end, "activeTasksBefore": jobs.count])
            task.taskDescription = "\(record.item.sha256):\(index)"
            task.priority = (priorities[record.item.sha256] ?? []).contains(index) ? URLSessionTask.highPriority : URLSessionTask.defaultPriority
            task.countOfBytesClientExpectsToReceive = range.count
            jobs[task.taskIdentifier] = Job(key: record.item.sha256, index: index, task: task)
            if CatalogTransferDiagnostics.isEnabled && diagnosticResumeDates.count < 4_096 { diagnosticResumeDates[task.taskIdentifier] = Date() }
            CatalogTransferDiagnostics.shared.record("task.resume", ["taskID": task.taskIdentifier, "range": index, "restored": false])
            task.resume()
        }
    }
    private func completedBytes(_ record: Record) -> Int64 {
        record.completed.reduce(0) { $0 + CatalogByteRange.range($1, size: record.item.byteSize).count }
    }
    /// Byte progress arrives many times a second per range; coalesce it to about 4 Hz.
    /// State changes (finished, failed, saved) still publish immediately through publish().
    private var lastPublish = Date.distantPast
    private var progressPublishScheduled = false
    private func publishProgress() {
        let wait = 0.25 - Date().timeIntervalSince(lastPublish)
        if wait <= 0 { publish(); return }
        guard !progressPublishScheduled else { return }
        progressPublishScheduled = true
        queue.asyncAfter(deadline: .now() + wait) {
            self.progressPublishScheduled = false
            self.publish()
        }
    }

    private func publish() {
        lastPublish = Date()
        var contentStates: [String: CatalogDownloadState] = [:]
        for (sha, record) in records {
            let item = record.item
            let completed = completedBytes(record)
            let transferred = jobs.values.filter { $0.key == sha }.reduce(Int64(0)) { $0 + $1.bytes }
            let phase: CatalogDownloadState.Phase
            if record.saved { phase = .saved }
            else if record.failure != nil { phase = .failed }
            else if verifying.contains(sha) || completed == item.byteSize { phase = .verifying }
            else { phase = .saving }
            contentStates[sha] = CatalogDownloadState(phase: phase,
                downloadedBytes: record.saved ? item.byteSize : min(item.byteSize, completed + transferred),
                totalBytes: item.byteSize, errorMessage: record.failure ?? notices[sha])
        }
        var states: [String: CatalogDownloadState] = [:]
        for item in itemsByID.values {
            if let failure = rejectedItems[item.id] {
                states[item.id] = CatalogDownloadState(phase: .failed, downloadedBytes: 0, totalBytes: item.byteSize, errorMessage: failure)
            } else {
                states[item.id] = contentStates[item.sha256]
            }
        }
        let sortByTitle: (CatalogMediaItem, CatalogMediaItem) -> Bool = { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        CatalogTransferDiagnostics.shared.record("publish.enqueued", ["records": contentStates.count, "activeTasks": jobs.count], minimumInterval: 0.25)
        onContentStatesChange?(contentStates)
        if let onSavedFiles {
            var files: [String: URL] = [:]
            for record in records.values where record.saved {
                files["\(record.item.sha256):\(record.item.byteSize)"] = finalURL(record)
            }
            onSavedFiles(files)
        }
        onChange?(states, itemsByID.values.sorted(by: sortByTitle), records.values.filter(\.saved).map(\.item).sorted(by: sortByTitle))
        // A failed recovered record can publish from inside the initial pump;
        // wait until every initial complete file has been scheduled for verification.
        if restored && hasFinishedInitialRestorePump && verifying.isEmpty && !didReportRestoredInventory {
            didReportRestoredInventory = true
            onRestoredSavedInventory?()
        }
    }
    private func fail(_ key: String, error: Error, item: CatalogMediaItem? = nil) {
        if records[key] == nil, let item {
            guard (try? validate(item)) != nil else {
                rejectedItems[item.id] = error.localizedDescription
                publish()
                return
            }
            records[key] = Record(item: item)
        }
        guard var record = records[key] else { return }
        if case CatalogTransferError.validatorChanged = error {
            record.resetETagOnRetry = true
        }
        let nsError = error as NSError
        if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError)
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == 28) {
            record.failure = CatalogTransferError.diskFull.localizedDescription
        } else { record.failure = error.localizedDescription }
        records[key] = record
        try? persist(record)
        let cancelled = jobs.filter { $0.value.key == key }
        for (identifier, job) in cancelled { settle(identifier); job.task.cancel() }
        publish()
        notifyLoaders(key)
    }
    private func handleFailure(_ job: Job, error: Error) {
        let retryable: Bool
        if case CatalogTransferError.response(_, let retry) = error { retryable = retry }
        else if let error = error as? URLError {
            retryable = [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .backgroundSessionWasDisconnected].contains(error.code)
        } else if case CatalogTransferError.incomplete = error { retryable = true }
        else { retryable = false }
        let key = "\(job.key):\(job.index)"
        let count = attempts[key, default: 0] + 1
        attempts[key] = count
        guard retryable, count <= 5 else { fail(job.key, error: error); pump(); return }
        notices[job.key] = "Connection interrupted. Retrying automatically…"
        let delay = pow(2, Double(count))
        retryAfter[key] = Date().addingTimeInterval(delay)
        queue.asyncAfter(deadline: .now() + delay) { self.pump() }
        publish()
        pump()
    }

    // Delegate callbacks from a relaunched background session can arrive before
    // getAllTasks completes. Reconstruct the identity from the persisted descriptor.
    private func job(for task: URLSessionTask) -> Job? {
        if let job = jobs[task.taskIdentifier] {
            guard let record = records[job.key], matchesSource(task, record: record) else {
                rejectObsoleteTask(task)
                return nil
            }
            return job
        }
        guard !settledTasks.contains(task.taskIdentifier), let download = task as? URLSessionDownloadTask,
              let descriptor = task.taskDescription, let (key, index) = Self.decodeJob(descriptor),
              // A range that finished while discovery runs is kept: its bytes are already here, and
              // a local original found later still cancels further work (suspendRedundantJobs).
              let record = records[key], !record.saved, record.failure == nil, !usesExistingCopy(record),
              index >= 0, index < CatalogByteRange.count(for: record.item.byteSize),
              !record.completed.contains(index) else { return nil }
        guard matchesSource(task, record: record) else { rejectObsoleteTask(task); return nil }
        let job = Job(key: key, index: index, task: download)
        jobs[task.taskIdentifier] = job
        return job
    }
    private func matchesSource(_ task: URLSessionTask, record: Record) -> Bool {
        // currentRequest can be a CDN redirect. The original URL identifies the
        // publisher source registered for these bytes, including signed URL refreshes.
        task.originalRequest?.url == record.item.url
    }
    private func rejectObsoleteTask(_ task: URLSessionTask) {
        settle(task.taskIdentifier)
        task.cancel()
        CatalogTransferDiagnostics.shared.record("task.obsoleteSourceRejected", ["taskID": task.taskIdentifier])
    }
    private func settle(_ identifier: Int) {
        jobs.removeValue(forKey: identifier)
        settledTasks.insert(identifier)
    }

    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        guard let job = job(for: task) else { return }
        CatalogTransferDiagnostics.shared.record("task.waitingForConnectivity", ["taskID": task.taskIdentifier, "range": job.index])
        notices[job.key] = "Waiting for a network connection…"
        publish()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard var job = job(for: downloadTask), let record = records[job.key] else { return }
        notices.removeValue(forKey: job.key)
        if CatalogTransferDiagnostics.isEnabled && !job.diagnosticProgressReported {
            job.diagnosticProgressReported = true
            CatalogTransferDiagnostics.shared.record("task.firstProgress", ["taskID": downloadTask.taskIdentifier,
                "range": job.index, "bytesWritten": bytesWritten, "totalBytesWritten": totalBytesWritten,
                "httpStatus": (downloadTask.response as? HTTPURLResponse)?.statusCode ?? -1])
        }
        let range = CatalogByteRange.range(job.index, size: record.item.byteSize)
        do {
            if !job.responseChecked, let response = downloadTask.response as? HTTPURLResponse {
                try range.validate(response, size: record.item.byteSize)
                job.responseChecked = true
            }
            guard totalBytesWritten <= range.count else { throw CatalogTransferError.incomplete }
            let firstProgress = job.bytes == 0
            job.bytes = min(range.count, totalBytesWritten)
            jobs[downloadTask.taskIdentifier] = job
            // A range's first bytes publish at once (the transfer visibly starts); later ones coalesce.
            if firstProgress { publish() } else { publishProgress() }
        } catch {
            settle(downloadTask.taskIdentifier)
            downloadTask.cancel()
            handleFailure(job, error: error)
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let job = job(for: downloadTask), var record = records[job.key], record.failure == nil else { return }
        CatalogTransferDiagnostics.shared.record("range.downloadComplete", ["taskID": downloadTask.taskIdentifier,
            "range": job.index, "itemID": record.item.id])
        settle(downloadTask.taskIdentifier)
        do {
            let range = CatalogByteRange.range(job.index, size: record.item.byteSize)
            guard let response = downloadTask.response as? HTTPURLResponse else { throw CatalogTransferError.incomplete }
            try range.validate(response, size: record.item.byteSize)
            guard validFile(location, size: range.count) else { throw CatalogTransferError.incomplete }
            if let etag = response.value(forHTTPHeaderField: "ETag") {
                if let previous = record.etag, previous != etag {
                    throw CatalogTransferError.validatorChanged("The media changed during download. Refresh the catalog before retrying.")
                }
                record.etag = etag
            }
            try createPart(record)
            CatalogTransferDiagnostics.shared.record("range.copy.start", ["taskID": downloadTask.taskIdentifier, "range": job.index, "bytes": range.count])
            let source = try FileHandle(forReadingFrom: location)
            defer { try? source.close() }
            let destination = try FileHandle(forWritingTo: partURL(record))
            defer { try? destination.close() }
            try destination.seek(toOffset: UInt64(range.start))
            while let data = try source.read(upToCount: 262_144), !data.isEmpty { try destination.write(contentsOf: data) }
            CatalogTransferDiagnostics.shared.record("range.copy.end", ["taskID": downloadTask.taskIdentifier, "range": job.index])
            CatalogTransferDiagnostics.shared.record("range.fsync.start", ["taskID": downloadTask.taskIdentifier, "range": job.index])
            try destination.synchronize()
            CatalogTransferDiagnostics.shared.record("range.fsync.end", ["taskID": downloadTask.taskIdentifier, "range": job.index])
            record.completed.insert(job.index)
            records[job.key] = record
            // Persist the bitmap only after bytes reach durable storage. A crash between
            // these writes merely repeats this chunk; it cannot mark missing bytes saved.
            try persist(record)
            priorities[job.key]?.removeAll { $0 == job.index }
            retryAfter.removeValue(forKey: "\(job.key):\(job.index)")
            attempts.removeValue(forKey: "\(job.key):\(job.index)")
            CatalogTransferDiagnostics.shared.record("range.available", ["taskID": downloadTask.taskIdentifier, "range": job.index])
            notifyLoaders(job.key)
            pump()
            publish()
        } catch { handleFailure(job, error: error) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard CatalogTransferDiagnostics.isEnabled else { return }
        let identity = task.taskDescription.flatMap(Self.decodeJob)
        let diagnostics = CatalogTransferDiagnostics.shared
        let resumedAt = diagnosticResumeDates.removeValue(forKey: task.taskIdentifier)
        var transactions: [[String: Any]] = []
        for metric in metrics.transactionMetrics {
            var row: [String: Any] = ["reusedConnection": metric.isReusedConnection,
                "proxyConnection": metric.isProxyConnection, "resourceFetchType": metric.resourceFetchType.rawValue,
                "responseBodyBytesReceived": metric.countOfResponseBodyBytesReceived]
            if let protocolName = metric.networkProtocolName { row["networkProtocol"] = protocolName }
            let dates: [(String, Date?)] = [("fetchStart", metric.fetchStartDate),
                ("dnsStart", metric.domainLookupStartDate), ("dnsEnd", metric.domainLookupEndDate),
                ("connectStart", metric.connectStartDate), ("tlsStart", metric.secureConnectionStartDate),
                ("tlsEnd", metric.secureConnectionEndDate), ("connectEnd", metric.connectEndDate),
                ("requestStart", metric.requestStartDate), ("requestEnd", metric.requestEndDate),
                ("responseStart", metric.responseStartDate), ("responseEnd", metric.responseEndDate)]
            for (name, date) in dates { if let date { row[name] = diagnostics.metricOffset(date) } }
            if let resumedAt {
                if let fetch = metric.fetchStartDate { row["resumeToFetchStartSeconds"] = fetch.timeIntervalSince(resumedAt) }
                if let request = metric.requestStartDate { row["resumeToRequestStartSeconds"] = request.timeIntervalSince(resumedAt) }
                if let response = metric.responseStartDate { row["resumeToResponseStartSeconds"] = response.timeIntervalSince(resumedAt) }
            }
            transactions.append(row)
        }
        diagnostics.record("task.metrics", ["taskID": task.taskIdentifier, "range": identity?.1 ?? -1,
            "taskStart": diagnostics.metricOffset(metrics.taskInterval.start), "taskDuration": metrics.taskInterval.duration,
            "redirectCount": metrics.redirectCount, "transactions": transactions])
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        CatalogTransferDiagnostics.shared.record("task.completed", ["taskID": task.taskIdentifier,
            "errorDomain": (error as NSError?)?.domain ?? "", "errorCode": (error as NSError?)?.code ?? 0])
        guard let job = job(for: task) else { return }
        settle(task.taskIdentifier)
        handleFailure(job, error: error ?? CatalogTransferError.incomplete)
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        backgroundEventsFinished = true
        completeBackgroundEvents()
    }
    private func completeBackgroundEvents() {
        guard verifying.isEmpty, let completion = backgroundCompletion else { return }
        backgroundCompletion = nil
        backgroundEventsFinished = false
        DispatchQueue.main.async { completion() }
    }
    private func finishFile(_ key: String) {
        guard let record = records[key], !record.saved, record.failure == nil, !verifying.contains(key) else { return }
        let part = partURL(record)
        guard validFile(part, size: record.item.byteSize) else { fail(key, error: CatalogTransferError.incomplete); return }
        verifying.insert(key)
        CatalogTransferDiagnostics.shared.record("file.verification.start", ["itemID": record.item.id, "bytes": record.item.byteSize])
        // Gigabyte checksum reads must not block loading requests or the main actor.
        validationQueue.async {
            let result: Result<String, Error> = Result {
                let file = try FileHandle(forReadingFrom: part)
                defer { try? file.close() }
                var checksum = SHA256()
                while let bytes = try file.read(upToCount: 1_048_576), !bytes.isEmpty { checksum.update(data: bytes) }
                return checksum.finalize().map { String(format: "%02x", $0) }.joined()
            }
            self.queue.async {
                self.verifying.remove(key)
                CatalogTransferDiagnostics.shared.record("file.verification.end", ["itemID": record.item.id])
                do {
                    guard var current = self.records[key], current.failure == nil else {
                        self.publish()
                        self.completeBackgroundEvents()
                        return
                    }
                    guard try result.get() == key else {
                        current.completed.removeAll()
                        current.etag = nil
                        self.records[key] = current
                        try? FileManager.default.removeItem(at: part)
                        throw CatalogTransferError.checksum
                    }
                    let final = self.finalURL(current)
                    if FileManager.default.fileExists(atPath: final.path) { try FileManager.default.removeItem(at: final) }
                    try FileManager.default.moveItem(at: part, to: final)
                    current.saved = true
                    self.records[key] = current
                    try self.persist(current)
                    self.notifyLoaders(key)
                    self.publish()
                } catch { self.fail(key, error: error) }
                if self.backgroundEventsFinished { self.completeBackgroundEvents() }
            }
        }
    }

    fileprivate func register(_ loader: CatalogResourceLoader) {
        queue.async { self.loaders[loader.id] = WeakLoader(value: loader) }
    }
    fileprivate func unregister(_ id: UUID) {
        queue.async {
            self.loaders.removeValue(forKey: id)
            self.suspendRedundantJobs()
            self.pump()
        }
    }
    private func notifyLoaders(_ key: String) {
        loaders = loaders.filter { $0.value.value != nil }
        for loader in loaders.values.compactMap(\.value) where loader.item.sha256 == key { loader.fulfillPendingRequests() }
    }
    fileprivate func read(_ item: CatalogMediaItem, offset: Int64, count: Int) throws -> Data? {
        guard let record = records[item.sha256] else { return nil }
        if let failure = record.failure { throw CatalogTransferError.response(failure, retryable: false) }
        let index = CatalogByteRange.index(at: offset)
        guard record.saved || record.completed.contains(index) else {
            prioritize(item.sha256, index: index)
            pump()
            return nil
        }
        let range = CatalogByteRange.range(index, size: item.byteSize)
        let length = min(Int(range.end - offset + 1), count)
        let file = try FileHandle(forReadingFrom: record.saved ? finalURL(record) : partURL(record))
        defer { try? file.close() }
        try file.seek(toOffset: UInt64(offset))
        guard let bytes = try file.read(upToCount: length), bytes.count == length else { throw CatalogTransferError.incomplete }
        return bytes
    }
}

nonisolated private final class CatalogResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let id = UUID()
    let item: CatalogMediaItem
    private let core: CatalogTransferCore
    private var requests: [ObjectIdentifier: AVAssetResourceLoadingRequest] = [:]
    private var diagnosticRequestSequence = 0
    private var diagnosticRequestIDs: [ObjectIdentifier: Int] = [:]
    private var diagnosticResponded: Set<ObjectIdentifier> = []
    private var diagnosticWaitOffsets: [ObjectIdentifier: Int64] = [:]
    init(item: CatalogMediaItem, core: CatalogTransferCore) {
        self.item = item
        self.core = core
        super.init()
        core.register(self)
    }
    deinit { core.unregister(id) }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        if let information = loadingRequest.contentInformationRequest {
            information.contentType = UTType(mimeType: item.mimeType)?.identifier ?? UTType(filenameExtension: item.fileExtension)?.identifier
            information.contentLength = item.byteSize
            information.isByteRangeAccessSupported = true
        }
        let requestID = ObjectIdentifier(loadingRequest)
        if CatalogTransferDiagnostics.isEnabled {
            diagnosticRequestSequence += 1
            diagnosticRequestIDs[requestID] = diagnosticRequestSequence
            CatalogTransferDiagnostics.shared.record("loader.request", ["loaderID": id.uuidString, "itemID": item.id,
                "requestID": diagnosticRequestSequence, "offset": loadingRequest.dataRequest?.requestedOffset ?? -1,
                "length": loadingRequest.dataRequest?.requestedLength ?? 0,
                "toEnd": loadingRequest.dataRequest?.requestsAllDataToEndOfResource ?? false,
                "contentInformation": loadingRequest.contentInformationRequest != nil])
        }
        requests[requestID] = loadingRequest
        fulfillPendingRequests()
        return true
    }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let requestID = ObjectIdentifier(loadingRequest)
        diagnosticFinish(requestID, event: "loader.cancelled")
        requests.removeValue(forKey: requestID)
        // Playback cancellation intentionally does not cancel permanent saving.
    }
    private func diagnosticFinish(_ request: ObjectIdentifier, event: String) {
        guard CatalogTransferDiagnostics.isEnabled else { return }
        CatalogTransferDiagnostics.shared.record(event, ["loaderID": id.uuidString, "itemID": item.id,
            "requestID": diagnosticRequestIDs[request] ?? -1])
        diagnosticRequestIDs.removeValue(forKey: request)
        diagnosticResponded.remove(request)
        diagnosticWaitOffsets.removeValue(forKey: request)
    }
    func fulfillPendingRequests() {
        for (id, request) in Array(requests) {
            guard !request.isCancelled, !request.isFinished else {
                diagnosticFinish(id, event: "loader.retired")
                requests.removeValue(forKey: id)
                continue
            }
            guard let dataRequest = request.dataRequest else {
                request.finishLoading()
                diagnosticFinish(id, event: "loader.informationFinished")
                requests.removeValue(forKey: id)
                continue
            }
            do {
                guard dataRequest.requestedOffset >= 0, dataRequest.requestedOffset <= item.byteSize else { throw CatalogTransferError.incomplete }
                let requestedEnd = dataRequest.requestedOffset.addingReportingOverflow(Int64(dataRequest.requestedLength))
                guard !requestedEnd.overflow else { throw CatalogTransferError.incomplete }
                let end = dataRequest.requestsAllDataToEndOfResource ? item.byteSize : min(item.byteSize, requestedEnd.partialValue)
                var offset = max(dataRequest.currentOffset, dataRequest.requestedOffset)
                var supplied = 0
                while offset < end, supplied < 2_097_152 {
                    guard let bytes = try core.read(item, offset: offset, count: Int(min(262_144, end - offset))) else {
                        if CatalogTransferDiagnostics.isEnabled && diagnosticWaitOffsets[id] != offset {
                            diagnosticWaitOffsets[id] = offset
                            CatalogTransferDiagnostics.shared.record("loader.waitingForRange", ["loaderID": self.id.uuidString,
                                "requestID": diagnosticRequestIDs[id] ?? -1, "offset": offset, "range": CatalogByteRange.index(at: offset)])
                        }
                        break
                    }
                    dataRequest.respond(with: bytes)
                    if CatalogTransferDiagnostics.isEnabled && diagnosticResponded.insert(id).inserted {
                        CatalogTransferDiagnostics.shared.record("loader.firstResponse", ["loaderID": self.id.uuidString,
                            "requestID": diagnosticRequestIDs[id] ?? -1, "offset": offset, "bytes": bytes.count,
                            "range": CatalogByteRange.index(at: offset)])
                    }
                    offset += Int64(bytes.count)
                    supplied += bytes.count
                }
                if offset >= end {
                    request.finishLoading()
                    diagnosticFinish(id, event: "loader.finished")
                    requests.removeValue(forKey: id)
                } else if supplied >= 2_097_152 {
                    core.queue.async { [weak self] in self?.fulfillPendingRequests() }
                }
            } catch {
                request.finishLoading(with: error)
                diagnosticFinish(id, event: "loader.failed")
                requests.removeValue(forKey: id)
            }
        }
    }
}
