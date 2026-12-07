import AVFoundation
import Foundation
import CryptoKit

/// Hold replacement requests while the harness controls old delegate events.
/// No response timing or actual HTTP cancellation ordering is involved.
nonisolated final class HoldingTransferProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}

nonisolated final class TransferStateProbe: @unchecked Sendable {
    // Read and written only on CatalogTransferCore.queue.
    var state: CatalogDownloadState?
    var restorationCompletion: (@Sendable ([URLSessionTask]) -> Void)?
}

@main
struct VerifyMediaTransfer {
    @MainActor static func main() async {
        do { try await run(); exit(0) }
        catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
    }
    struct Failure: Error, CustomStringConvertible { let description: String }
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(description: message) }
    }
    @MainActor static func run() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 6 else { throw Failure(description: "usage: driver MODE ROOT URL FIXTURE SHA256") }
        let mode = arguments[1]
        let root = URL(fileURLWithPath: arguments[2], isDirectory: true)
        let url = URL(string: arguments[3])!
        let fixture = URL(fileURLWithPath: arguments[4])
        let digest = arguments[5]
        let size = (try FileManager.default.attributesOfItem(atPath: fixture.path)[.size] as! NSNumber).int64Value
        let item = CatalogMediaItem(id: "test-media", kind: mode == "existing-local-copy" ? .video : .audio, title: "Test media", artist: nil, duration: 120,
                                    byteSize: mode == "disk-full" ? 5_000_000_000_000 : size,
                                    sha256: mode == "checksum" ? String(repeating: "0", count: 64) : (mode == "invalid" ? "../escape" : digest),
                                    url: url, artworkURL: nil, mimeType: "audio/wav", fileExtension: "wav", version: "v1")
        if mode == "late-cancel-retry" {
            try verifyLateCancellation(item: item, root: root)
            print("PASS: rapid Retry ignores both delayed cancellation callbacks from the failed attempt")
            return
        }
        if mode == "stale-source-delegate" || mode == "stale-source-403" {
            try await verifyStaleSource(item: item, root: root, fixture: fixture, realHTTPFailure: mode == "stale-source-403")
            print("PASS: \(mode): obsolete source callback cannot change refreshed transfer state or durable ranges")
            return
        }
        if mode == "stale-source-restore" {
            try verifyStaleRestoration(item: item, root: root, fixture: fixture)
            print("PASS: getAllTasks rejects obsolete URL while adopting the current source and retaining durable ranges")
            return
        }
        let rotatesETag = mode == "etag-rotation-retry" || mode == "etag-mismatch-retry"
        if mode == "existing-local-copy" {
            try verifyExistingLocalCopy(item: item, root: root, fixture: fixture)
            print("PASS: local originals suppress restored/new jobs; removal resumes; active streaming survives; closing player suspends redundant jobs; Remove Download")
            return
        }
        if rotatesETag { try seedPartial(item: item, root: root, fixture: fixture, etag: "\"fixture-v1\"") }
        // Exercise offsets past UInt32.max using the actual production partition code.
        for length: Int64 in [1, 1_048_576, 1_048_577, 10_000_003, 4_609_000_123] {
            var offset: Int64 = 0
            for index in 0..<CatalogByteRange.count(for: length) {
                let range = CatalogByteRange.range(index, size: length)
                try require(range.start == offset && range.end >= range.start, "range partition gap/overflow")
                try require(CatalogByteRange.index(at: range.start) == index, "range index mismatch")
                try require(CatalogByteRange.index(at: range.end) == index, "range end index mismatch")
                offset = range.end + 1
            }
            try require(offset == length, "partition size mismatch")
        }
        let transfer = CatalogMediaTransfer.testing(rootURL: root)
        var player: AVPlayer?
        if mode == "playback" {
            let playerItem = transfer.playerItem(for: item)
            let current = AVPlayer(playerItem: playerItem)
            current.isMuted = true
            current.volume = 0
            player = current
            current.play()
        } else {
            transfer.startSaving(item)
            // Five rapid taps must share the existing jobs and content file.
            for _ in 0..<5 { transfer.startSaving(item) }
        }
        let deadline = Date().addingTimeInterval(45)
        var playbackStarted = false
        var seekStarted = false
        var seekFinished = false
        var retriedRotatedETag = false
        while Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
            let state = transfer.states[item.id]
            if mode == "partial", let data = try? Data(contentsOf: root.appendingPathComponent(digest + ".json")),
               let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let completed = json["completed"] as? [Int], completed.contains(0) {
                try require(state?.phase == .saving, "partial state already complete")
                print("PASS: persisted partial first range; process exiting mid-download")
                fflush(stdout)
                _exit(0)
            }
            if let player {
                if !playbackStarted, player.currentTime().seconds > 0.15 {
                    try require(state?.phase != .saved, "playback waited for the full download")
                    playbackStarted = true
                    print("PASS: playback started while permanent saving remained incomplete")
                }
                if playbackStarted && !seekStarted {
                    seekStarted = true
                    player.seek(to: CMTime(seconds: 100, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                        seekFinished = finished
                    }
                }
                if let failure = player.currentItem?.error { throw failure }
            }
            if state?.phase == .failed {
                let message = state?.errorMessage ?? ""
                if rotatesETag {
                    // startSaving and UI delivery are asynchronous. A queued v1
                    // failure is not evidence that the v2 retry failed.
                    if retriedRotatedETag && !transfer.registeredItems.contains(where: { $0.id == item.id && $0.version == "v2" }) { continue }
                    try require(!retriedRotatedETag, "same URL/SHA Retry retained an obsolete ETag: \(message)")
                    try require(message.contains(mode == "etag-rotation-retry" ? "HTTP 412" : "changed during download"), "wrong initial ETag failure: \(message)")
                    let completed = try completedRanges(item: item, root: root)
                    try require(completed.contains(0), "ETag failure discarded the durable first range")
                    try require(transfer.localURL(for: item) == nil, "ETag failure advertised incomplete media as saved")
                    retriedRotatedETag = true
                    // A refreshed catalog can update metadata without changing URL or SHA.
                    let refreshed = replacing(item, version: "v2")
                    transfer.startSaving(refreshed)
                    print("PASS: \(mode): failure retained durable bytes; explicit Retry uses refreshed metadata")
                    continue
                }
                let expected: String?
                switch mode {
                case "bad-status": expected = "HTTP 200"
                case "bad-range": expected = "different media range"
                case "etag": expected = "changed during download"
                case "checksum": expected = "checksum"
                case "disk-full": expected = "enough storage"
                case "invalid": expected = "invalid download metadata"
                default: expected = nil
                }
                guard let expected else { throw Failure(description: "unexpected failure: \(message)") }
                try require(message.contains(expected), "wrong error: \(message)")
                try require(transfer.localURL(for: item) == nil, "failed file advertised as local")
                if mode == "checksum" { try require(!FileManager.default.fileExists(atPath: root.appendingPathComponent(item.sha256 + ".part").path), "bad checksum part retained") }
                if mode == "invalid" { try require((try? FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty) == true, "invalid metadata wrote outside safe paths") }
                print("PASS: \(mode): \(message)")
                return
            }
            if state?.phase == .saved {
                if rotatesETag { try require(retriedRotatedETag, "ETag fixture did not exercise a failure and explicit Retry") }
                if mode == "playback" && (!playbackStarted || !seekFinished || (player?.currentTime().seconds ?? 0) < 99) { continue }
                guard let local = transfer.localURL(for: item) else { throw Failure(description: "saved state has no local file") }
                let bytes = try Data(contentsOf: local, options: .mappedIfSafe)
                let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                try require(hash == digest, "saved bytes differ")
                try require(!FileManager.default.fileExists(atPath: root.appendingPathComponent(digest + ".part").path), "final part file still present")
                try require(transfer.savedItems.contains(where: { $0.sha256 == digest }), "saved inventory missing item")
                if mode == "offline" || mode == "playback" {
                    let asset = transfer.playerItem(for: item).asset
                    let duration = try await asset.load(.duration)
                    try require(duration.seconds > 119, "offline media metadata invalid")
                }
                if mode == "playback" { print("PASS: seek to undownloaded distant range and silent playback") }
                if mode == "invalid-same-sha" {
                    try await verifyRejectedReplacement(transfer: transfer, item: item, root: root, local: local)
                }
                print("PASS: \(mode): SHA256 verified, atomic final file and saved inventory")
                return
            }
        }
        throw Failure(description: "timed out; state=\(String(describing: transfer.states[item.id])), player=\(String(describing: player?.currentItem?.status)), time=\(String(describing: player?.currentTime().seconds))")
    }

    static func replacing(_ item: CatalogMediaItem, url: URL? = nil, version: String? = nil, byteSize: Int64? = nil) -> CatalogMediaItem {
        CatalogMediaItem(id: item.id, kind: item.kind, title: item.title, artist: item.artist, duration: item.duration,
                         byteSize: byteSize ?? item.byteSize, sha256: item.sha256, url: url ?? item.url,
                         artworkURL: item.artworkURL, mimeType: item.mimeType, fileExtension: item.fileExtension,
                         version: version ?? item.version)
    }

    @MainActor static func verifyExistingLocalCopy(item: CatalogMediaItem, root: URL, fixture: URL) throws {
        try seedPartial(item: item, root: root, fixture: fixture)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HoldingTransferProtocol.self]
        let core = CatalogTransferCore(rootURL: root, configuration: configuration, deferVideoRestoration: true)
        let oldSession = URLSession(configuration: configuration)
        defer { oldSession.invalidateAndCancel() }
        let oldTasks = (0..<20).map { _ in oldSession.downloadTask(with: item.url) }
        let oldTask = oldTasks.last!
        oldTask.taskDescription = "\(item.sha256):1"
        core.testingGetAllTasks = { $0([oldTask]) }
        core.restore()
        core.queue.sync {}
        try require(core.testingActiveJobCount == 0, "video restoration started before local discovery")
        core.setExistingLocalCopies([item])
        core.finishLocalDiscovery()
        core.queue.sync {}
        try require(core.testingActiveJobCount == 0, "restoration duplicated a verified local original")
        core.startSaving(item)
        try require(core.testingActiveJobCount == 0, "a new save duplicated a verified local original")
        core.setExistingLocalCopies([])
        try require(core.testingActiveJobCount > 0, "removed local original prevented resumed saving")
        core.queue.sync {
            core.urlSession(oldSession, task: oldTask, didCompleteWithError: URLError(.cancelled))
        }
        let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(item.sha256 + ".json"))) as! [String: Any]
        try require(receipt["failure"] == nil, "late restored cancellation poisoned newly resumed saving")
        var loader: AnyObject? = core.testingRetainLoader(for: item)
        core.setExistingLocalCopies([item])
        try require(core.testingActiveJobCount > 0, "recognizing an original starved an active encoded stream")
        withExtendedLifetime(loader) {}
        loader = nil
        try require(core.testingActiveJobCount == 0, "closing player kept redundant downloads running")
        let completed = try completedRanges(item: item, root: root)
        try require(completed == [0], "local reuse destroyed durable partial bytes")

        // Remove Download: refused while a player reads the item, then deletes every file.
        func remove() -> Bool {
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var result = false
            core.removeSaved(item) { result = $0; done.signal() }
            done.wait()
            return result
        }
        var reader: AnyObject? = core.testingRetainLoader(for: item)
        try require(!remove(), "removed a download while a player was reading it")
        withExtendedLifetime(reader) {}
        reader = nil
        try require(remove(), "Remove Download refused an idle item")
        for name in [item.sha256 + ".part", item.sha256 + ".json"] {
            try require(!FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path), "Remove Download left \(name)")
        }
        try require(core.localURL(for: item) == nil && core.testingActiveJobCount == 0, "removed item still saved or downloading")
    }

    static func seedPartial(item: CatalogMediaItem, root: URL, fixture: URL, etag: String? = nil) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let first = CatalogByteRange.range(0, size: item.byteSize)
        let bytes = try Data(contentsOf: fixture).prefix(Int(first.count))
        try bytes.write(to: root.appendingPathComponent(item.sha256 + ".part"))
        let encodedItem = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
        var receipt: [String: Any] = ["item": encodedItem, "completed": [0], "saved": false]
        if let etag { receipt["etag"] = etag }
        try JSONSerialization.data(withJSONObject: receipt).write(to: root.appendingPathComponent(item.sha256 + ".json"))
    }

    static func completedRanges(item: CatalogMediaItem, root: URL) throws -> Set<Int> {
        let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(item.sha256 + ".json"))) as! [String: Any]
        return Set(receipt["completed"] as! [Int])
    }

    @MainActor static func verifyRejectedReplacement(transfer: CatalogMediaTransfer, item: CatalogMediaItem, root: URL, local: URL) async throws {
        let receiptURL = root.appendingPathComponent(item.sha256 + ".json")
        let verifiedReceipt = try Data(contentsOf: receiptURL)
        let malformed = replacing(item, version: "invalid-v2", byteSize: item.byteSize + 1)
        transfer.startSaving(malformed)
        let deadline = Date().addingTimeInterval(3)
        while transfer.states[item.id]?.phase != .failed && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try require(transfer.states[item.id]?.errorMessage?.contains("invalid download metadata") == true, "incompatible same-SHA metadata was not rejected")
        try require(transfer.state(for: item)?.phase == .saved, "malformed replacement poisoned the original saved state")
        try require(transfer.state(for: malformed) == nil, "wrong-size candidate inherited the original saved state")
        try require(transfer.localURL(for: item) == local && transfer.localURL(for: malformed) == nil, "malformed replacement changed verified local access")
        try require(transfer.savedItems.contains(item), "malformed replacement removed or replaced verified saved inventory")
        let after = try Data(contentsOf: receiptURL)
        try require(after == verifiedReceipt, "rejected metadata mutated the verified content receipt")
        let receipt = try JSONSerialization.jsonObject(with: after) as! [String: Any]
        try require(receipt["failure"] == nil, "rejected metadata poisoned the verified record or its loaders")
        let bytes = try Data(contentsOf: local, options: .mappedIfSafe)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try require(hash == item.sha256, "rejected metadata modified verified media bytes")
        print("PASS: incompatible same-SHA metadata rejected without changing verified state, receipt, bytes, or local access")
    }

    /// The old task was not known when startSaving refreshed its URL. A later
    /// delegate event must not reconstruct it solely from SHA and range index.
    @MainActor static func verifyStaleSource(item: CatalogMediaItem, root: URL, fixture: URL, realHTTPFailure: Bool) async throws {
        try seedPartial(item: item, root: root, fixture: fixture)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HoldingTransferProtocol.self]
        let core = CatalogTransferCore(rootURL: root, configuration: configuration)
        let probe = TransferStateProbe()
        core.onChange = { states, _, _ in probe.state = states[item.id] }
        let oldSession = URLSession(configuration: realHTTPFailure ? .ephemeral : configuration)
        defer { oldSession.invalidateAndCancel() }
        // Keep simulated old task identifiers disjoint from the three held replacements.
        var request = URLRequest(url: item.url)
        let range = CatalogByteRange.range(1, size: item.byteSize)
        request.setValue("bytes=\(range.start)-\(range.end)", forHTTPHeaderField: "Range")
        let tasks = (0..<20).map { _ in oldSession.downloadTask(with: request) { _, _, _ in } }
        let oldTask = tasks.last!
        oldTask.taskDescription = "\(item.sha256):1"
        let refreshed = replacing(item, url: item.url.appendingPathComponent("fresh"), version: "v2")
        core.startSaving(refreshed)
        let initial = core.queue.sync { probe.state }
        try require(initial?.phase == .saving, "refreshed source did not start saving")
        if realHTTPFailure {
            oldTask.resume()
            let deadline = Date().addingTimeInterval(5)
            while oldTask.state != .completed && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try require((oldTask.response as? HTTPURLResponse)?.statusCode == 403, "stale source fixture did not receive HTTP 403")
            core.queue.sync {
                core.urlSession(oldSession, downloadTask: oldTask, didFinishDownloadingTo: root.appendingPathComponent("obsolete-response"))
            }
        } else {
            let waiting = core.queue.sync {
                core.urlSession(oldSession, taskIsWaitingForConnectivity: oldTask)
                return probe.state
            }
            try require(waiting?.errorMessage == initial?.errorMessage, "obsolete source was adopted by a connectivity callback")
            core.queue.sync {
                core.urlSession(oldSession, task: oldTask, didCompleteWithError: URLError(.badServerResponse))
            }
        }
        let final = core.queue.sync { probe.state }
        try require(final?.phase == .saving, "obsolete source failure poisoned refreshed URL: \(final?.errorMessage ?? "missing state")")
        let completed = try completedRanges(item: item, root: root)
        try require(completed == [0], "obsolete callback changed durable range inventory")
        let receipt = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(item.sha256 + ".json"))) as! [String: Any]
        try require(receipt["failure"] == nil, "obsolete source persisted a new failure")
        let storedItem = receipt["item"] as! [String: Any]
        try require(storedItem["url"] as? String == refreshed.url.absoluteString, "obsolete callback restored stale source metadata")
        try require(core.localURL(for: refreshed) == nil, "unfinished refreshed transfer advertised as saved")
    }

    /// Hold the real production getAllTasks completion across a catalog URL
    /// refresh, then deliver old and current tasks together in the same snapshot.
    @MainActor static func verifyStaleRestoration(item: CatalogMediaItem, root: URL, fixture: URL) throws {
        try seedPartial(item: item, root: root, fixture: fixture)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HoldingTransferProtocol.self]
        let core = CatalogTransferCore(rootURL: root, configuration: configuration)
        let probe = TransferStateProbe()
        core.onChange = { states, _, _ in probe.state = states[item.id] }
        core.testingGetAllTasks = { completion in probe.restorationCompletion = completion }
        let oldSession = URLSession(configuration: configuration)
        defer { oldSession.invalidateAndCancel() }
        var oldRequest = URLRequest(url: item.url)
        let oldRange = CatalogByteRange.range(1, size: item.byteSize)
        oldRequest.setValue("bytes=\(oldRange.start)-\(oldRange.end)", forHTTPHeaderField: "Range")
        let tasks = (0..<20).map { _ in oldSession.downloadTask(with: oldRequest) }
        let oldTask = tasks.last!
        oldTask.taskDescription = "\(item.sha256):1"
        let refreshed = replacing(item, url: item.url.appendingPathComponent("fresh"), version: "v2")
        var currentRequest = URLRequest(url: refreshed.url)
        let currentRange = CatalogByteRange.range(2, size: item.byteSize)
        currentRequest.setValue("bytes=\(currentRange.start)-\(currentRange.end)", forHTTPHeaderField: "Range")
        let currentTask = oldSession.downloadTask(with: currentRequest)
        currentTask.taskDescription = "\(item.sha256):2"

        core.restore()
        let requested = core.queue.sync { probe.restorationCompletion != nil }
        try require(requested, "fixture did not intercept the outstanding getAllTasks callback")
        core.startSaving(refreshed)
        core.queue.sync { probe.restorationCompletion?([oldTask, currentTask]) }
        let restored = core.queue.sync { probe.state }
        try require(oldTask.state == .canceling || oldTask.state == .completed, "getAllTasks adopted an obsolete source URL")
        try require(currentTask.state == .running, "getAllTasks failed to resume a valid current-source task")
        try require(restored?.phase == .saving, "restoration did not preserve the refreshed save")

        let afterCallbacks = core.queue.sync {
            core.urlSession(oldSession, task: oldTask, didCompleteWithError: URLError(.badServerResponse))
            core.urlSession(oldSession, downloadTask: currentTask, didWriteData: 13, totalBytesWritten: 13,
                            totalBytesExpectedToWrite: CatalogByteRange.range(2, size: item.byteSize).count)
            return probe.state
        }
        try require(afterCallbacks?.phase == .saving && afterCallbacks?.errorMessage == nil, "rejected source callback poisoned restored current task")
        try require(afterCallbacks?.downloadedBytes == CatalogByteRange.range(0, size: item.byteSize).count + 13,
                    "valid adopted task no longer contributes progress")
        let completed = try completedRanges(item: item, root: root)
        try require(completed == [0], "restoration changed durable range inventory")
        try require(core.localURL(for: refreshed) == nil, "restored incomplete transfer advertised as saved")
    }

    /// Reproduce a relaunched session's callbacks using real suspended download
    /// tasks. A terminal failure cancels two sibling tasks; deliver their delayed
    /// cancellation events only after Retry has cleared the persisted failure.
    @MainActor static func verifyLateCancellation(item: CatalogMediaItem, root: URL) throws {
        try require(CatalogByteRange.count(for: item.byteSize) >= 3, "cancellation regression needs three concurrent ranges")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encodedItem = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
        let receipt: [String: Any] = ["item": encodedItem, "completed": [], "saved": false]
        try JSONSerialization.data(withJSONObject: receipt).write(to: root.appendingPathComponent(item.sha256 + ".json"))

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HoldingTransferProtocol.self]
        let core = CatalogTransferCore(rootURL: root, configuration: configuration)
        let probe = TransferStateProbe()
        core.onChange = { states, _, _ in probe.state = states[item.id] }
        let oldSession = URLSession(configuration: configuration)
        defer { oldSession.invalidateAndCancel() }
        // The new core session starts task identifiers at 1 and holds three
        // requests. Keep the simulated old session's identifiers disjoint.
        let tasks = (0..<6).map { _ in oldSession.downloadTask(with: item.url) }
        let oldTasks = Array(tasks.suffix(3))
        for (index, task) in oldTasks.enumerated() { task.taskDescription = "\(item.sha256):\(index)" }
        let initialFailure: CatalogDownloadState? = core.queue.sync {
            for task in oldTasks { core.urlSession(oldSession, taskIsWaitingForConnectivity: task) }
            core.urlSession(oldSession, task: oldTasks[0], didCompleteWithError: URLError(.badServerResponse))
            return probe.state
        }
        try require(initialFailure?.phase == .failed, "terminal response did not fail the original attempt")

        core.startSaving(item)
        let (beforeCancellation, afterCancellation): (CatalogDownloadState?, CatalogDownloadState?) = core.queue.sync {
            let before = probe.state
            for task in oldTasks.dropFirst() {
                core.urlSession(oldSession, task: task, didCompleteWithError: URLError(.cancelled))
            }
            return (before, probe.state)
        }
        try require(beforeCancellation?.phase == .saving, "Retry did not clear the original failure")
        try require(afterCancellation?.phase == .saving, "delayed cancellation poisoned Retry: \(afterCancellation?.errorMessage ?? "missing state")")
        let persisted = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(item.sha256 + ".json"))) as! [String: Any]
        try require(persisted["failure"] == nil, "delayed cancellation persisted a new failure")
        try require(core.localURL(for: item) == nil, "unfinished Retry was advertised as saved")
    }
}
