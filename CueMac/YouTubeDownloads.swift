import AppKit
import Combine
import Foundation

struct YouTubeDownloadJob: Decodable, Identifiable, Equatable {
    let id: String
    let url: String
    let videoID: String
    let provider: String?
    let kind: String?
    let childIDs: [String]?
    let parentIDs: [String]?
    let independentlyRequested: Bool?
    let totalCount: Int?
    let completedCount: Int?
    let localCount: Int?
    let failedCount: Int?
    let unavailableCount: Int?
    let title: String
    let phase: String
    let progress: Double?
    let localPath: String?
    let duration: Double?
    let error: String?
    let backupVersion: String?
    let createdAt: String
    let updatedAt: String

    var isPlaylist: Bool { kind == "playlist" }
    var isActive: Bool { ["queued", "resolving", "downloading", "downloaded", "backingUp"].contains(phase) }
    func canRetry(backupConfigured: Bool) -> Bool {
        ["failed", "cancelled", "partial"].contains(phase) || (phase == "savedLocally" && backupConfigured)
    }
    var isAudio: Bool { !isPlaylist && (kind == "audio" || provider == "soundcloud") }
    var providerName: String { provider == "soundcloud" ? "SoundCloud" : "YouTube" }
    var playlistTotal: Int { max(0, totalCount ?? ((childIDs?.count ?? 0) + max(0, unavailableCount ?? 0))) }
    var playlistCompleted: Int { min(playlistTotal, max(0, completedCount ?? 0)) }
    var playlistSaved: Int { min(playlistTotal, max(playlistCompleted, localCount ?? 0)) }
    func playlistProgress(backupConfigured: Bool) -> Double? {
        guard playlistTotal > 0 else { return nil }
        return Double(backupConfigured ? playlistCompleted : playlistSaved) / Double(playlistTotal)
    }
    var playlistSummary: String? {
        guard isPlaylist, playlistTotal > 0 else { return nil }
        var parts = [String]()
        if playlistSaved > playlistCompleted {
            parts.append("\(playlistSaved) of \(playlistTotal) saved on this Mac")
        }
        if playlistCompleted > 0 || parts.isEmpty {
            parts.append("\(playlistCompleted) of \(playlistTotal) backed up")
        }
        if let failedCount, failedCount > 0 {
            parts.append("\(failedCount) \(failedCount == 1 ? "needs" : "need") attention")
        }
        if let unavailableCount, unavailableCount > 0 { parts.append("\(unavailableCount) unavailable") }
        return parts.joined(separator: " · ")
    }
    var fileURL: URL? {
        guard !isPlaylist, let localPath, localPath.hasPrefix("/") else { return nil }
        let root: URL
        switch provider {
        case nil, "youtube": root = MacLibrary.youTubeFolder
        case "soundcloud": root = MacLibrary.soundCloudFolder
        default: return nil
        }
        let url = URL(fileURLWithPath: localPath).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/"),
              url.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else { return nil }
        return url
    }

    var status: String {
        if isPlaylist {
            switch phase {
            case "queued": return "Playlist queued"
            case "resolving": return "Finding playlist items…"
            case "downloading": return "Downloading playlist…"
            case "savedLocally": return "Playlist saved on this Mac"
            case "complete": return "Playlist saved on this Mac · backed up to Cue"
            case "partial", "failed": return "Playlist needs attention"
            case "cancelled": return "Playlist cancelled · saved files kept"
            default: return "Preparing playlist…"
            }
        }
        switch phase {
        case "queued": return "Queued"
        case "resolving": return isAudio ? "Finding track…" : "Finding video…"
        case "downloading": return "Downloading to this Mac…"
        case "downloaded": return "Saved on this Mac · waiting for backup"
        case "savedLocally": return "Saved on this Mac"
        case "backingUp": return "Saved on this Mac · backing up and verifying…"
        case "complete": return "Saved on this Mac · backed up to Cue"
        case "cancelled": return localPath == nil ? "Cancelled" : "Saved on this Mac · backup cancelled"
        case "failed": return localPath == nil ? "Download failed" : "Saved on this Mac · backup needs attention"
        case "unavailable": return "Unavailable"
        default: return "Preparing…"
        }
    }
}

enum DownloadQueuePresentation {
    static func topLevelJobs(in jobs: [YouTubeDownloadJob]) -> [YouTubeDownloadJob] {
        let childIDs = Set(jobs.filter(\.isPlaylist).flatMap { $0.childIDs ?? [] })
        return jobs.filter { $0.isPlaylist || !childIDs.contains($0.id) || $0.independentlyRequested != false }
    }

    static func children(of playlist: YouTubeDownloadJob, in jobs: [YouTubeDownloadJob]) -> [YouTubeDownloadJob] {
        let byID = jobs.reduce(into: [String: YouTubeDownloadJob]()) { $0[$1.id] = $1 }
        // Keep repeated entries: their shared job may occur more than once in the source playlist.
        return (playlist.childIDs ?? []).compactMap { byID[$0] }
    }

    static func looksLikePlaylist(_ text: String) -> Bool {
        guard let url = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = url.host?.lowercased() else { return false }
        if ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be", "www.youtu.be"].contains(host) {
            return url.queryItems?.contains { $0.name == "list" && !($0.value ?? "").isEmpty } ?? false
        }
        let parts = url.path.split(separator: "/")
        return ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"].contains(host)
            && parts.count >= 3 && parts[1] == "sets"
    }
}

/// Talks only to the per-user download service. Cloud credentials never enter the app.
@MainActor
final class YouTubeDownloads: ObservableObject {
    @Published var isPresented = false
    @Published private(set) var jobs: [YouTubeDownloadJob] = []
    @Published private(set) var isConnected = false
    @Published private(set) var backupConfigured = false
    @Published private(set) var isSubmitting = false
    @Published private(set) var isReconnecting = false
    @Published private(set) var connectionIssue: String?
    @Published var actionError: String?
    private var polling: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    var topLevelJobs: [YouTubeDownloadJob] { DownloadQueuePresentation.topLevelJobs(in: jobs) }
    var activeCount: Int { topLevelJobs.filter(\.isActive).count }
    var localPaths: [String] { jobs.compactMap { $0.fileURL?.path }.sorted() }

    func children(of playlist: YouTubeDownloadJob) -> [YouTubeDownloadJob] {
        DownloadQueuePresentation.children(of: playlist, in: jobs)
    }

    private struct Connection: Decodable { let port: Int; let token: String }
    private struct Snapshot: Decodable { let jobs: [YouTubeDownloadJob]; let backupConfigured: Bool }
    private struct JobResponse: Decodable { let job: YouTubeDownloadJob }
    private struct Failure: Decodable { let error: String }
    private struct ServiceError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 40
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    func start() {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func refresh() async {
        if let refreshTask { await refreshTask.value; return }
        let task = Task { await readSnapshot() }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    func reconnect() async {
        guard !isReconnecting else { return }
        isReconnecting = true
        actionError = nil
        defer { isReconnecting = false }
        // launchd can still be starting the helper after the installer finishes.
        for attempt in 0..<4 {
            if attempt > 0 {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            await refresh()
            if isConnected { return }
        }
    }

    private func readSnapshot() async {
        do {
            let snapshot: Snapshot = try await request("/v1/jobs")
            // This polls every 2 s; republishing unchanged values would redraw the sidebar and grid each time.
            let sorted = snapshot.jobs.sorted { $0.createdAt > $1.createdAt }
            if jobs != sorted { jobs = sorted }
            if backupConfigured != snapshot.backupConfigured { backupConfigured = snapshot.backupConfigured }
            if !isConnected { isConnected = true }
            if connectionIssue != nil { connectionIssue = nil }
        } catch {
            if isConnected { isConnected = false }
            let issue = error.localizedDescription
            if connectionIssue != issue { connectionIssue = issue }
        }
    }

    @discardableResult func submit(_ text: String) async -> Bool {
        guard !isSubmitting else { return false }
        isSubmitting = true
        actionError = nil
        defer { isSubmitting = false }
        do {
            let _: JobResponse = try await request("/v1/jobs", body: ["url": text.trimmingCharacters(in: .whitespacesAndNewlines)])
            await refresh()
            return true
        } catch {
            actionError = error.localizedDescription
            return false
        }
    }

    func retry(_ job: YouTubeDownloadJob) async { await action("retry", job: job) }
    func cancel(_ job: YouTubeDownloadJob) async { await action("cancel", job: job) }

    private func action(_ name: String, job: YouTubeDownloadJob) async {
        actionError = nil
        do {
            let _: JobResponse = try await request("/v1/jobs/\(job.id)/\(name)", body: [:])
            await refresh()
        } catch { actionError = error.localizedDescription }
    }

    /// The helper rewrites connection.json when it restarts; re-read it only when it changes
    /// (this is consulted on every 2-second poll).
    private var cachedConnection: (modified: Date, connection: Connection)?
    private func currentConnection() throws -> Connection {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let file = support.appendingPathComponent("CueYouTube/connection.json")
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else {
            cachedConnection = nil
            throw ServiceError(message: "Cue is waiting for its download helper. Open Install Cue.command from the Cue for Mac download to set it up on this Mac.")
        }
        if let cachedConnection, cachedConnection.modified == modified { return cachedConnection.connection }
        guard let data = try? Data(contentsOf: file),
              let connection = try? JSONDecoder().decode(Connection.self, from: data),
              (1024...65535).contains(connection.port), connection.token.count >= 32 else {
            cachedConnection = nil
            throw ServiceError(message: "Cue couldn’t read its download helper settings. Open Install Cue.command from the Cue for Mac download to repair them.")
        }
        cachedConnection = (modified, connection)
        return connection
    }

    private func request<T: Decodable>(_ path: String, body: [String: String]? = nil) async throws -> T {
        let connection = try currentConnection()
        let url = URL(string: "http://127.0.0.1:\(connection.port)\(path)")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(connection.token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            // SoundCloud short links may need three bounded redirect requests before queueing.
            if path == "/v1/jobs" { request.timeoutInterval = 35 }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        let responseData: Data
        let response: URLResponse
        do {
            (responseData, response) = try await session.data(for: request)
        } catch let error as URLError where [.cannotConnectToHost, .networkConnectionLost, .timedOut].contains(error.code) {
            throw ServiceError(message: "The download helper on this Mac isn’t responding. Reconnect, or open Install Cue.command from the Cue for Mac download to restart it.")
        }
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 401 || response.statusCode == 403 {
                cachedConnection = nil
                throw ServiceError(message: "The download helper rejected the connection. Reconnect to read its current settings, or open Install Cue.command again.")
            }
            throw ServiceError(message: (try? JSONDecoder().decode(Failure.self, from: responseData))?.error
                ?? "The download helper returned HTTP \(response.statusCode). Try again.")
        }
        do {
            return try JSONDecoder().decode(T.self, from: responseData)
        } catch {
            throw ServiceError(message: "The download helper returned an unreadable response. Open Install Cue.command from the same release as this app to update it.")
        }
    }
}
