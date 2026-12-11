import AVKit
import Combine
import CryptoKit
import SwiftUI

let musicHost = "cue-personal-library.robotics-news.workers.dev"
private let publicHost = "cue-media.ricburton.com"
private let streamHost = "customer-ei7bc41b1iiaqd9y.cloudflarestream.com"

struct Mix: Codable, Identifiable, Sendable {
    let title: String
    let sha256: String
    let byteSize: Int64
    let fileExtension: String
    let url: URL
    // A compatibility rendition uses the same playlist identity as its original.
    var originalSHA256: String?
    private var identity: String {
        guard let originalSHA256,
              originalSHA256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { return sha256 }
        return originalSHA256
    }
    let artist: String?
    let streamHLSURL: URL?
    let artworkURL: URL?
    var sourceURL: URL?
    let duration: Double?
    var isVideo: Bool { ["mp4", "m4v", "mov", "webm"].contains(fileExtension.lowercased()) }
    var detail: String {
        let time = duration.flatMap { $0.isFinite && $0 > 0 ? Duration.seconds($0).formatted(.time(pattern: .hourMinuteSecond)) : nil }
        return [artist, time, isVideo ? "Video" : "Audio"].compactMap { $0 }.joined(separator: " · ")
    }
    var isTranscoded: Bool { url.host == streamHost }
    var id: String { (isTranscoded ? "stream-" : "") + identity }
    var filename: String { id + "." + fileExtension }

    var isValid: Bool {
        let alphabet = CharacterSet(charactersIn: "0123456789abcdef")
        return sha256.count == 64 && sha256.unicodeScalars.allSatisfy(alphabet.contains)
            && ["mp3","mp4","m4a","mov","m4v","webm","aac","wav","flac","opus","ogg"].contains(fileExtension.lowercased())
            && byteSize > 0 && url.scheme == "https" && [musicHost, publicHost, streamHost].contains(url.host)
    }
}

private struct Catalog: Codable {
    // Decode each record independently so a single bad row never blanks the rest of Music.
    private struct Record: Decodable {
        var value: Mix?
        init(from decoder: Decoder) throws {
            guard var mix = try? Mix(from: decoder), mix.isValid else { return }
            if mix.url.host == musicHost, mix.originalSHA256 == nil {
                struct Identity: Decodable { let id: String }
                mix.originalSHA256 = try? Identity(from: decoder).id
            }
            value = mix
        }
    }
    private enum CodingKeys: String, CodingKey { case items, etag, host }
    init(items: [Mix], etag: String?, host: String?) {
        self.items = items
        self.etag = etag
        self.host = host
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decode([Record].self, forKey: .items).compactMap(\.value)
        guard !items.isEmpty else { throw URLError(.cannotParseResponse) }
        etag = try container.decodeIfPresent(String.self, forKey: .etag)
        host = try container.decodeIfPresent(String.self, forKey: .host)
    }

    let items: [Mix]
    var etag: String?
    var host: String?
}

@MainActor
final class TransferProgress: ObservableObject {
    @Published var fractions: [String: Double] = [:]
}

@MainActor
final class LibraryDownloads: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = LibraryDownloads()
    static let sessionID = "Explore.Cue.offline-library"
    @Published var items: [Mix] = []
    @Published var pending: Set<String> = []
    @Published var saved: Set<String> = []
    @Published var message: String?
    @Published var ready = false
    @Published private(set) var refreshing = false
    let progress = TransferProgress()
    @Published private(set) var failed = Set<String>()
    private var queued: [Mix] = []
    private var active: [String: URLSessionDownloadTask] = [:]
    private var cachedETag: String?
    private var cachedHost: String?
    private var refreshID = UUID()
    private var queueURL: URL { directory.appendingPathComponent("downloads.json") }
    var completion: (() -> Void)? {
        didSet { if completion != nil { finishBackgroundEvents() } }
    }
    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Cue Library", isDirectory: true)
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.httpMaximumConnectionsPerHost = 3
        config.sessionSendsLaunchEvents = true
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()
    private override init() {
        super.init()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            for file in files where file.lastPathComponent.hasPrefix("verifying-") {
                try? FileManager.default.removeItem(at: file)
            }
            if let data = try? Data(contentsOf: directory.appendingPathComponent("catalog.json")) {
                let catalog = try JSONDecoder().decode(Catalog.self, from: data)
                items = catalog.items.filter(\.isValid)
                cachedETag = catalog.etag
                cachedHost = catalog.host
                scan()
            }
        } catch { message = error.localizedDescription }
        if items.isEmpty,
           let url = Bundle.main.url(forResource: "PublicCatalog", withExtension: "json"),
           let data = try? Data(contentsOf: url), let catalog = try? JSONDecoder().decode(Catalog.self, from: data) {
            items = catalog.items
            scan()
        }
        Task {
            let tasks = await session.allTasks
            for case let task as URLSessionDownloadTask in tasks where task.state != .completed {
                guard let mix = Self.mix(for: task) else { continue }
                active[mix.id] = task
            }
            if let data = try? Data(contentsOf: queueURL),
               let ids = try? JSONDecoder().decode([String].self, from: data) {
                let catalog = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                var seen = Set(active.keys).union(saved).union(checking)
                queued = ids.compactMap { catalog[$0] }.filter { seen.insert($0.id).inserted }
            }
            pending = Set(active.keys).union(queued.map(\.id)).union(checking)
            ready = true
            startWaitingDownloads()
        }
    }
    private func scan() {
        saved = Set(items.filter { FileManager.default.fileExists(atPath: local($0).path) }.map(\.id))
    }
    func local(_ mix: Mix) -> URL { directory.appendingPathComponent(mix.filename) }
    func refresh() async {
        let id = UUID()
        refreshID = id
        refreshing = true
        defer { if refreshID == id { refreshing = false } }
        let endpoint = URL(string: "https://" + musicHost + "/cue/catalog.json")!
        let host = endpoint.absoluteString
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("ios", forHTTPHeaderField: "X-Cue-Client")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if host == cachedHost, !items.isEmpty, let cachedETag {
            request.setValue(cachedETag, forHTTPHeaderField: "If-None-Match")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard refreshID == id, let http = response as? HTTPURLResponse else { return }
            if http.statusCode == 304 && request.value(forHTTPHeaderField: "If-None-Match") != nil {
                message = nil
                return
            }
            guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
            let catalog = try JSONDecoder().decode(Catalog.self, from: data)

            var seen = Set<String>()
            var next = catalog.items.filter { seen.insert($0.id).inserted }
            // Keep offline copies even if the shared catalog changes.
            next += items.filter { (saved.contains($0.id) || pending.contains($0.id)) && seen.insert($0.id).inserted }
            let etag = http.value(forHTTPHeaderField: "ETag")
            let cache = Catalog(items: next, etag: etag, host: host)
            do {
                try JSONEncoder().encode(cache).write(to: directory.appendingPathComponent("catalog.json"), options: .atomic)
                message = nil
            } catch { message = "Music is available, but the list couldn’t be saved for offline use." }
            items = next
            cachedETag = etag
            cachedHost = host
            scan()
        } catch {
            guard refreshID == id, !Task.isCancelled else { return }
            message = "Library refresh failed. " + error.localizedDescription
        }
    }
    func playbackURL(for mix: Mix, preferSaved: Bool = true) async throws -> URL {
        if preferSaved && saved.contains(mix.id) {
            if FileManager.default.fileExists(atPath: local(mix).path) { return local(mix) }
            saved.remove(mix.id)
        }
        if let stream = mix.streamHLSURL, stream.scheme == "https", stream.host == streamHost { return stream }
        if mix.url.host == musicHost && !mix.url.path.hasPrefix("/cue/") {
            // Refresh older cached metadata before attempting a stream on the upgraded server.
            await refresh()
            guard let fresh = items.first(where: { $0.id == mix.id }), fresh.url.path.hasPrefix("/cue/") else {
                throw URLError(.resourceUnavailable)
            }
            return fresh.url
        }
        return mix.url
    }
    func downloadAll() { enqueue(items) }
    func download(_ mix: Mix) { enqueue([mix]) }

    func enqueue(_ mixes: [Mix]) {
        guard ready else { return }
        var seen = saved.union(pending)
        let remaining = mixes.filter { seen.insert($0.id).inserted }
        guard !remaining.isEmpty else { return }
        let required = (remaining + queued).reduce(Int64(0)) { $0 + $1.byteSize }
        if let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           required > capacity {
            let space = ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
            message = "These downloads need about " + space + ". Free up space or download fewer mixes."
            return
        }
        message = nil
        pending.formUnion(remaining.map(\.id))
        failed.subtract(remaining.map(\.id))
        queued.append(contentsOf: remaining)
        startWaitingDownloads()
    }

    private func saveQueue() {
        do {
            let ids = Array(checking) + Array(active.keys) + queued.map(\.id)
            let data = try JSONEncoder().encode(ids)
            try data.write(to: queueURL, options: .atomic)
        } catch { message = "Couldn’t save the download queue. " + error.localizedDescription }
    }

    private func startWaitingDownloads() {
        guard ready else { return }
        // Keep a small window scheduled in iOS. The rest survive process restarts on disk.
        while active.count + checking.count < 12, !queued.isEmpty {
            let mix = queued.removeFirst()
            let request = URLRequest(url: mix.url)
            do {
                let description = try JSONEncoder().encode(mix)
                let task = session.downloadTask(with: request)
                task.taskDescription = String(decoding: description, as: UTF8.self)
                active[mix.id] = task
                task.resume()
            } catch {
                pending.remove(mix.id)
                failed.insert(mix.id)
                message = error.localizedDescription
            }
        }
        saveQueue()
    }

    func cancelQueuedDownloads() {
        pending.subtract(queued.map(\.id))
        queued.removeAll()
        saveQueue()
        for task in active.values { task.cancel() }
    }

    func cancel(_ mix: Mix) {
        if let task = active[mix.id] {
            task.cancel()
        } else if !checking.contains(mix.id) {
            queued.removeAll { $0.id == mix.id }
            pending.remove(mix.id)
            saveQueue()
        }
    }

    func removeDownload(_ mix: Mix) {
        guard saved.contains(mix.id) else { return }
        if LibraryPlayer.shared.mix?.id == mix.id { LibraryPlayer.shared.unloadLocalCopy() }
        do {
            let file = local(mix)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            saved.remove(mix.id)
        } catch { message = error.localizedDescription }
    }

    private static func mix(for task: URLSessionTask) -> Mix? {
        guard let text = task.taskDescription, let mix = try? JSONDecoder().decode(Mix.self, from: Data(text.utf8)), mix.isValid else { return nil }
        return mix
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        MainActor.assumeIsolated {
            guard let id = active.first(where: { $0.value.taskIdentifier == downloadTask.taskIdentifier })?.key else { return }
            let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            if fraction - (progress.fractions[id] ?? -1) >= 0.01 { progress.fractions[id] = fraction }
        }
    }

    private func finish(_ mix: Mix, error: Error? = nil) {
        active.removeValue(forKey: mix.id)
        checking.remove(mix.id)
        progress.fractions.removeValue(forKey: mix.id)
        pending.remove(mix.id)
        if let error, (error as? URLError)?.code != .cancelled {
            failed.insert(mix.id)
            message = mix.title + " — " + error.localizedDescription
        }
        startWaitingDownloads()
        finishBackgroundEvents()
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        MainActor.assumeIsolated {
            guard let mix = Self.mix(for: downloadTask) else { return }
            let stage = directory.appendingPathComponent("verifying-" + UUID().uuidString + "." + mix.fileExtension)
            do {
                guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                try FileManager.default.moveItem(at: location, to: stage)
                active.removeValue(forKey: mix.id)
                checking.insert(mix.id)
                progress.fractions[mix.id] = 1
                Task {
                    do {
                        let transcoded = mix.isTranscoded
                        let checksum = mix.sha256
                        try await Task.detached(priority: .utility) {
                            let handle = try FileHandle(forReadingFrom: stage)
                            defer { try? handle.close() }
                            var hash = SHA256()
                            var size: Int64 = 0
                            while let part = try handle.read(upToCount: 1024*1024), !part.isEmpty {
                                size += Int64(part.count)
                                hash.update(data: part)
                            }
                            if transcoded {
                                guard size > 0, try await AVURLAsset(url: stage).load(.isPlayable) else { throw URLError(.cannotDecodeContentData) }
                            } else {
                                let actual = hash.finalize().map { String(format:"%02x",$0) }.joined()
                                guard actual == checksum, size == mix.byteSize else { throw URLError(.cannotDecodeContentData) }
                            }
                        }.value
                        var verified = local(mix)
                        if !FileManager.default.fileExists(atPath: verified.path) {
                            try FileManager.default.moveItem(at: stage, to: verified)
                        }
                        var values = URLResourceValues()
                        values.isExcludedFromBackup = true
                        try? verified.setResourceValues(values)
                        saved.insert(mix.id)
                        finish(mix)
                    } catch { finish(mix, error: error) }
                    try? FileManager.default.removeItem(at: stage)
                }
            } catch { finish(mix, error: error) }
        }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        MainActor.assumeIsolated {
            if let mix = Self.mix(for: task) { finish(mix, error: error) }
        }
    }
    private var eventsDelivered = false
    private var checking = Set<String>()
    private func finishBackgroundEvents() {
        if eventsDelivered && checking.isEmpty, let callback = completion {
            eventsDelivered = false
            completion = nil
            callback()
        }
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated { eventsDelivered = true; finishBackgroundEvents() }
    }
}

final class LibraryAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard identifier == LibraryDownloads.sessionID else { completionHandler(); return }
        LibraryDownloads.shared.completion = completionHandler
    }
}
