import Foundation
import Combine
import Network
import Security
import CryptoKit
import OSLog

private let syncLog = Logger(subsystem: "Cue", category: "MomentsSync")

nonisolated struct MomentsSyncConnection: Codable, Equatable, Sendable {
    let endpoint: String
    let token: String

    func validatedURL() throws -> URL {
        guard let url = URL(string: endpoint), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              (43...128).contains(token.utf8.count),
              token.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else { throw MomentsSyncError.invalidConnection }
        return url
    }
}

nonisolated enum MomentsConnectionKeychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "\(Bundle.main.bundleIdentifier ?? "Cue").moments-sync",
         kSecAttrAccount as String: "server-connection"]
    }

    static func load() throws -> MomentsSyncConnection? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            syncLog.error("Keychain read failed: OSStatus \(status, privacy: .public)")
            throw MomentsSyncError.storageUnavailable
        }
        let value = try JSONDecoder().decode(MomentsSyncConnection.self, from: data)
        _ = try value.validatedURL()
        return value
    }

    static func save(_ connection: MomentsSyncConnection) throws {
        _ = try connection.validatedURL()
        let data = try JSONEncoder().encode(connection)
        let fields: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            fields.forEach { item[$0.key] = $0.value }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess, try load() == connection else { throw MomentsSyncError.storageUnavailable }
    }
}

/// Never forward this private bearer key to a redirect destination.
private final class MomentsSessionDelegate: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                               willPerformHTTPRedirection response: HTTPURLResponse,
                               newRequest request: URLRequest,
                               completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor
final class MomentsSyncClient: ObservableObject {
    static let shared = MomentsSyncClient()
    @Published private(set) var isSyncing = false
    @Published private(set) var isConnected = false
    @Published private(set) var isOnline = true
    @Published private(set) var message: String?
    @Published private(set) var lastBackup: Date?
    /// When this device last had its state confirmed by the server. (`lastBackup` is when the
    /// server first stored that exact state, which can be days earlier if nothing changed.)
    @Published private(set) var lastConfirmed: Date? = UserDefaults.standard.object(forKey: "momentsLastConfirmed") as? Date
    @Published private(set) var backedUpCount: Int?
    @Published private(set) var hasPendingChanges = true
    @Published private(set) var savedCount = 0
    @Published private(set) var endpoint = ""
    private var connection: MomentsSyncConnection?
    private let monitor = NWPathMonitor()
    private var monitorStarted = false
    private var scheduled: Task<Void, Never>?
    private var retryAttempt = 0
    private var mutationObserver: AnyCancellable?
    private var storageObserver: AnyCancellable?
    private var refreshAfterRequest = false
    private var connectionGeneration = 0
    private var pollTask: Task<Void, Never>?
    /// Only poll while the app is in front; iOS keeps running for background audio.
    private var isAppActive = true
    /// Successful responses that still lacked local changes; backs off instead of re-posting every second.
    private var unconfirmedStreak = 0
    /// Rejections only the user can resolve (wrong key, conflicting record) are not retried automatically.
    private var needsUserAction = false
    /// Pull other devices' changes while the app stays open (a Mac can sit open for hours).
    private static let pollInterval: Duration = .seconds(120)
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config, delegate: MomentsSessionDelegate(), delegateQueue: nil)
    }()

    private init() {
        updateLocalStatus()
        storageObserver = BookmarkManager.shared.$storageError.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }
        mutationObserver = NotificationCenter.default.publisher(for: .cueMomentsDidChange).sink { [weak self] _ in
            Task { @MainActor in
                self?.updateLocalStatus()
                self?.requestSync(immediate: false)
            }
        }
    }

    var statusText: String {
        if let error = BookmarkManager.shared.storageError { return error }
        if isSyncing { return "Backing up moments…" }
        if isConnected, let message { return message }
        if !isConnected { return savedCount == 0 ? "Connect moments backup" : "\(Self.moments(savedCount)) saved on this device" }
        if hasPendingChanges { return isOnline ? "Moments waiting to back up" : "Offline · moments saved on this device" }
        if let count = backedUpCount, lastBackup != nil { return "\(Self.moments(count)) backed up" }
        return "Checking moments backup…"
    }

    private static func moments(_ count: Int) -> String { count == 1 ? "1 moment" : "\(count) moments" }

    var statusSymbol: String {
        if BookmarkManager.shared.storageError != nil || message != nil { return "exclamationmark.icloud" }
        return isConnected && !hasPendingChanges && lastBackup != nil ? "checkmark.icloud" : "icloud.and.arrow.up"
    }

    func start() {
        loadConnectionAndProvisioning()
        if !monitorStarted {
            monitorStarted = true
            monitor.pathUpdateHandler = { [weak self] path in
                let online = path.status == .satisfied
                Task { @MainActor in
                    guard let self else { return }
                    let recovered = !self.isOnline && online
                    self.isOnline = online
                    if recovered { self.retryAttempt = 0; self.requestSync() }
                }
            }
            monitor.start(queue: DispatchQueue(label: "Cue.Moments.Network"))
        }
        if pollTask == nil {
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.pollInterval)
                    // Failures already retry on their own backoff schedule.
                    guard let self else { return }
                    if self.isAppActive, self.message == nil, !self.isSyncing { self.requestSync() }
                }
            }
        }
        requestSync()
    }

    func setActive(_ active: Bool) {
        isAppActive = active
    }

    func connect(endpoint: String, token: String) throws {
        let connection = MomentsSyncConnection(endpoint: endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
                                                token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        _ = try connection.validatedURL()
        try MomentsConnectionKeychain.save(connection)
        try adopt(connection)
        message = nil
        retryAttempt = 0
        needsUserAction = false
        requestSync()
    }

    private func adopt(_ value: MomentsSyncConnection) throws {
        let scope = SHA256.hash(data: Data((value.endpoint + "\0" + value.token).utf8)).map { String(format: "%02x", $0) }.joined()
        try BookmarkManager.shared.prepareForSync(scope: scope)
        ListeningLog.shared.useAccount(scope)
        if connection != nil, connection != value {
            lastConfirmed = nil
            UserDefaults.standard.removeObject(forKey: "momentsLastConfirmed")
        }
        if connection != value {
            connectionGeneration += 1
            progressUnsupported = false
            unsupportedSince = [:]
            lastProgressSync = nil
        }
        connection = value
        endpoint = value.endpoint
        isConnected = true
    }

    private func loadConnectionAndProvisioning() {
        do {
            if let stored = try MomentsConnectionKeychain.load() { try adopt(stored) }
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let provisioning = directory.appendingPathComponent("CueMomentsProvisioning.json")
            if FileManager.default.fileExists(atPath: provisioning.path) {
                let bytes = try Data(contentsOf: provisioning)
                guard bytes.count <= 16_384 else { throw MomentsSyncError.invalidConnection }
                let supplied = try JSONDecoder().decode(MomentsSyncConnection.self, from: bytes)
                _ = try supplied.validatedURL()
                try MomentsConnectionKeychain.save(supplied)
                try adopt(supplied)
                // Delete the temporary provisioning body only after a Keychain readback.
                try FileManager.default.removeItem(at: provisioning)
            }
        } catch {
            syncLog.error("Moments connection could not be loaded: \(String(describing: error), privacy: .public)")
            message = "Could not connect moments backup. Open backup settings to try again."
        }
    }

    /// Runs one sync to completion (for the app's background-task window before suspension).
    func syncBeforeSuspension() async {
        updateLocalStatus()
        guard isConnected, !needsUserAction, !isSyncing, BookmarkManager.shared.recoverStorage() else { return }
        scheduled?.cancel()
        await sync()
    }

    /// User-initiated sync: also retries rejections that are otherwise left for the user.
    func syncNow() {
        needsUserAction = false
        retryAttempt = 0
        requestSync()
    }

    func requestSync(immediate: Bool = true) {
        updateLocalStatus()
        guard !needsUserAction else { return }
        if !isConnected { syncLog.debug("Moments sync skipped: not connected") }
        guard isConnected, BookmarkManager.shared.recoverStorage() else { return }
        if isSyncing { refreshAfterRequest = true; return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .seconds(1)) }
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    private func sync() async {
        guard !isSyncing, isOnline, let connection else { return }
        let manager = BookmarkManager.shared
        guard manager.storageError == nil else { return }
        isSyncing = true
        message = nil
        refreshAfterRequest = false
        let generation = connectionGeneration
        do {
            let base = try connection.validatedURL()
            // Provisioning may supply either the server root or the exact sync URL.
            let url = base.path.hasSuffix("/v1/moments/sync") ? base : base.appendingPathComponent("v1/moments/sync")
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.httpMethod = "POST"
            request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let body = try JSONEncoder().encode(manager.syncDocument.state)
            guard body.count <= 4 * 1_024 * 1_024 else { throw MomentsHTTPError.tooLarge }
            request.httpBody = body
            let (data, rawResponse) = try await session.data(for: request)
            guard generation == connectionGeneration else { throw CancellationError() }
            guard let response = rawResponse as? HTTPURLResponse else { throw MomentsSyncError.invalidData }
            switch response.statusCode {
            case 200: break
            case 401, 403: throw MomentsHTTPError.authorization
            case 409: throw MomentsSyncError.conflictingRecord
            default: throw MomentsHTTPError.unavailable
            }
            guard data.count <= 32 * 1_024 * 1_024 else { throw MomentsSyncError.invalidData }
            let responseBody = try JSONDecoder().decode(MomentsSyncResponse.self, from: data)
            try manager.applySyncResponse(responseBody)
            lastConfirmed = Date()
            UserDefaults.standard.set(lastConfirmed, forKey: "momentsLastConfirmed")
            syncLog.info("Moments synced: \(responseBody.bookmarks.count) on server, revision \(responseBody.revision.prefix(8), privacy: .public)")
            await syncProgress(base: base, token: connection.token, generation: generation)
            await syncNotes(base: base, token: connection.token, generation: generation)
            await syncListening(base: base, token: connection.token, generation: generation)
            retryAttempt = 0
            message = nil
            unconfirmedStreak = manager.syncDocument.needsSync && !refreshAfterRequest ? unconfirmedStreak + 1 : 0
        } catch is CancellationError {
            // A replaced connection must not apply a response from the old account.
            refreshAfterRequest = true
        } catch {
            if case MomentsHTTPError.authorization = error { needsUserAction = true }
            if case MomentsSyncError.conflictingRecord = error { needsUserAction = true }
            if let failure = error as? MomentsHTTPError { message = failure.localizedDescription }
            else if let failure = error as? MomentsSyncError { message = failure.localizedDescription }
            else { message = "Backup could not reach the server. Your moments are saved on this device." }
            syncLog.error("Moments sync failed: \(String(describing: error), privacy: .public)")
            retryAttempt += 1
        }
        isSyncing = false
        updateLocalStatus()
        let delays: [Double] = [5, 15, 30, 60, 300]
        if message == nil && unconfirmedStreak > 0 {
            // The server answered but did not include every local change; don't hammer it.
            let delay = delays[min(unconfirmedStreak - 1, delays.count - 1)]
            scheduled = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                await self?.sync()
            }
        } else if message == nil && (hasPendingChanges || refreshAfterRequest) { requestSync(immediate: false) }
        else if message != nil && !needsUserAction && isConnected && isOnline {
            let delay = delays[min(max(retryAttempt - 1, 0), delays.count - 1)]
            scheduled = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                await self?.sync()
            }
        }
    }

    /// Resume positions ride along with each moments sync. Best effort: a failure here never
    /// affects the moments status, and a server without the endpoint (404) is skipped this session.
    @Published private(set) var progressUnsupported = false
    /// When each optional endpoint last answered 404. Rechecked after an hour, so a running app
    /// picks up a server upgrade (a request right after a deploy can still reach the old version).
    private var unsupportedSince: [String: Date] = [:]
    private func stillUnsupported(_ endpoint: String) -> Bool {
        guard let since = unsupportedSince[endpoint] else { return false }
        if Date().timeIntervalSince(since) < 3_600 { return true }
        unsupportedSince[endpoint] = nil
        return false
    }
    private func markUnsupported(_ endpoint: String) {
        unsupportedSince[endpoint] = Date()
        syncLog.info("Server has no \(endpoint, privacy: .public) sync yet; retrying in an hour")
    }
    /// Last successful resume-position exchange (this session).
    @Published private(set) var lastProgressSync: Date?
    private func syncProgress(base: URL, token: String, generation: Int) async {
        guard !stillUnsupported("progress") else { return }
        let root = base.path.hasSuffix("/v1/moments/sync")
            ? base.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() : base
        var request = URLRequest(url: root.appendingPathComponent("v1/progress/sync"), cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(BookmarkManager.shared.syncableProgress)
            let (data, response) = try await session.data(for: request)
            guard generation == connectionGeneration, let http = response as? HTTPURLResponse else { return }
            if http.statusCode == 404 { progressUnsupported = true; markUnsupported("progress"); return }
            progressUnsupported = false
            guard http.statusCode == 200, data.count <= 4 * 1_024 * 1_024 else {
                syncLog.error("Progress sync refused: HTTP \(http.statusCode, privacy: .public)")
                return
            }
            let remote = try JSONDecoder().decode(PlaybackProgressPayload.self, from: data)
            guard remote.schemaVersion == 1 else { return }
            let adopted = BookmarkManager.shared.applyRemoteProgress(remote)
            lastProgressSync = Date()
            if adopted > 0 { syncLog.info("Adopted \(adopted) resume positions from other devices") }
        } catch {
            syncLog.error("Progress sync failed: \(error.localizedDescription)")
        }
    }

    /// Moment names ride along like resume positions: best effort, skipped on 404.
    private func syncNotes(base: URL, token: String, generation: Int) async {
        guard !stillUnsupported("notes") else { return }
        let root = base.path.hasSuffix("/v1/moments/sync")
            ? base.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() : base
        var request = URLRequest(url: root.appendingPathComponent("v1/notes/sync"), cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(BookmarkManager.shared.syncableNotes)
            let (data, response) = try await session.data(for: request)
            guard generation == connectionGeneration, let http = response as? HTTPURLResponse else { return }
            if http.statusCode == 404 { markUnsupported("notes"); return }
            guard http.statusCode == 200, data.count <= 4 * 1_024 * 1_024 else {
                syncLog.error("Moment names sync refused: HTTP \(http.statusCode, privacy: .public)")
                return
            }
            let remote = try JSONDecoder().decode(MomentNotesPayload.self, from: data)
            guard remote.schemaVersion == 1 else { return }
            let adopted = BookmarkManager.shared.applyRemoteNotes(remote)
            if adopted > 0 { syncLog.info("Adopted \(adopted) moment names from other devices") }
        } catch {
            syncLog.error("Moment names sync failed: \(error.localizedDescription)")
        }
    }

    /// Listening stats from every device (each device owns its entry). Best effort, 404 skipped.
    private func syncListening(base: URL, token: String, generation: Int) async {
        guard !stillUnsupported("listening") else { return }
        let root = base.path.hasSuffix("/v1/moments/sync")
            ? base.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() : base
        var request = URLRequest(url: root.appendingPathComponent("v1/listening/sync"), cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try JSONEncoder().encode(ListeningLog.shared.syncPayload())
            let (data, response) = try await session.data(for: request)
            guard generation == connectionGeneration, let http = response as? HTTPURLResponse else { return }
            if http.statusCode == 404 { markUnsupported("listening"); return }
            guard http.statusCode == 200, data.count <= 4 * 1_024 * 1_024 else {
                syncLog.error("Listening sync refused: HTTP \(http.statusCode, privacy: .public)")
                return
            }
            let remote = try JSONDecoder().decode(ListeningPayload.self, from: data)
            guard remote.schemaVersion == 1 else { return }
            ListeningLog.shared.applyRemote(remote)
        } catch {
            syncLog.error("Listening sync failed: \(error.localizedDescription)")
        }
    }

    private func updateLocalStatus() {
        let manager = BookmarkManager.shared
        savedCount = manager.bookmarks.count
        hasPendingChanges = manager.syncDocument.needsSync
        lastBackup = manager.syncDocument.backedUpAt
        backedUpCount = manager.syncDocument.backedUpCount
    }
}

nonisolated private enum MomentsHTTPError: LocalizedError {
    case authorization, unavailable, tooLarge
    var errorDescription: String? {
        switch self {
        case .authorization: return "The server did not accept this recovery key. Reconnect in backup settings."
        case .tooLarge: return "This moments library exceeds the server’s request limit. All moments remain saved on this device."
        case .unavailable: return "The server could not confirm a backup yet. Your moments are saved on this device."
        }
    }
}
