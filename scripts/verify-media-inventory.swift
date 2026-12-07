import Foundation
import CryptoKit

nonisolated final class InventoryReadinessProbe: @unchecked Sendable {
    // Access is confined to the production core's serial queue.
    var callbacks = 0
    var publications = 0
    var saved: [CatalogMediaItem] = []
    var state: CatalogDownloadState?
    var sawVerifying = false
    var error: String?
}

@main struct VerifyInventoryReadiness {
    struct Failure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }
    static func main() async {
        do { try await run(); exit(0) }
        catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
    }
    static func run() async throws {
        let data = Data(repeating: 91, count: 1_200_000)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cue-readiness-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for mode in ["empty", "rename-recovery", "corrupt-recovery"] {
            let directory = root.appendingPathComponent(mode)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let item = CatalogMediaItem(id: mode, kind: .audio, title: mode, artist: nil, duration: 10,
                byteSize: Int64(data.count), sha256: sha, url: URL(string: "https://example.invalid/audio.wav")!,
                artworkURL: nil, mimeType: "audio/wav", fileExtension: "wav", version: "v1")
            if mode != "empty" {
                let bytes = mode == "corrupt-recovery" ? Data(repeating: 92, count: data.count) : data
                try bytes.write(to: directory.appendingPathComponent(sha + ".wav"))
                let jsonItem = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
                let receipt: [String: Any] = ["item": jsonItem, "completed": [0, 1], "saved": false]
                try JSONSerialization.data(withJSONObject: receipt).write(to: directory.appendingPathComponent(sha + ".json"))
            }
            let probe = InventoryReadinessProbe()
            let configuration = URLSessionConfiguration.ephemeral
            let core = CatalogTransferCore(rootURL: directory, configuration: configuration)
            core.onContentStatesChange = { states in
                probe.state = states[sha]
                probe.sawVerifying = probe.sawVerifying || states[sha]?.phase == .verifying
            }
            core.onChange = { _, _, saved in probe.publications += 1; probe.saved = saved }
            core.onRestoredSavedInventory = {
                probe.callbacks += 1
                if probe.publications == 0 { probe.error = "readiness preceded inventory publication" }
                if mode == "rename-recovery" && (probe.state?.phase != .saved || probe.saved != [item]) {
                    probe.error = "readiness preceded verified saved item delivery"
                }
                if mode == "corrupt-recovery" && (probe.state?.phase != .failed || !probe.saved.isEmpty) {
                    probe.error = "readiness preceded failed verification settlement"
                }
            }
            core.restore()
            for _ in 0..<250 {
                if core.queue.sync(execute: { probe.callbacks > 0 }) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let status = core.queue.sync { (probe.callbacks, probe.error, probe.sawVerifying) }
            try require(status.0 == 1, mode + ": readiness did not settle once")
            try require(status.1 == nil, mode + ": " + (status.1 ?? ""))
            try require(mode == "empty" || status.2, mode + ": verifying phase was not published")
            core.restore()
            try await Task.sleep(for: .milliseconds(40))
            try require(core.queue.sync { probe.callbacks } == 1, mode + ": readiness fired twice")
            try require((core.localURL(for: item) != nil) == (mode == "rename-recovery"), mode + ": incorrect offline result")
            print("PASS: " + mode + " readiness follows initial inventory/verification and fires exactly once")
        }
        let wrapper = CatalogMediaTransfer.testing(rootURL: root.appendingPathComponent("wrapper-empty"))
        try require(!wrapper.hasRestoredSavedInventory, "wrapper initial readiness should be false")
        for _ in 0..<250 {
            if wrapper.hasRestoredSavedInventory { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(wrapper.hasRestoredSavedInventory && wrapper.savedItems.isEmpty, "wrapper empty readiness did not reach main actor")
        print("PASS: empty published inventory readiness reaches main actor")
    }
}
