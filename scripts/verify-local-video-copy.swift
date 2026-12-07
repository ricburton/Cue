import Foundation
import CryptoKit
import Darwin

@main struct VerifyLocalCopy {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("already-here.mov")
        let bytes = Data("verified original video fixture".utf8)
        try bytes.write(to: source)
        let expected = CatalogFileFingerprint(sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), byteSize: Int64(bytes.count))
        let wrong = CatalogFileFingerprint(sha256: String(repeating: "f", count: 64), byteSize: Int64(bytes.count))
        let cache = root.appendingPathComponent("cache/fingerprints.json")
        let verifier = CatalogLocalCopyVerifier(cacheURL: cache)
        let match = try await verifier.match(candidates: [source], fingerprints: [wrong, expected])
        precondition(match?.url == source && match?.isAvailable == true, "Verified original reused directly despite encoded fingerprint differing")
        let sourceAfter = try Data(contentsOf: source)
        let filesAfter = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        precondition(sourceAfter == bytes, "No source mutation")
        precondition(filesAfter == ["already-here.mov", "cache"], "No duplicate media file")
        let mismatch = try await verifier.match(candidates: [source], fingerprints: [wrong])
        precondition(mismatch == nil, "Filename and size alone cannot match")
        let reloaded = CatalogLocalCopyVerifier(cacheURL: cache)
        let again = try await reloaded.match(candidates: [source], fingerprints: [expected])
        precondition(again?.isAvailable == true, "Verified cache survives a fresh verifier")
        let oldDate = try FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as! Date
        try Data(repeating: 88, count: bytes.count).write(to: source)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: source.path)
        precondition(match?.isAvailable == false, "Replacement invalidates an old match even with restored mtime and equal size")
        let changed = try await reloaded.match(candidates: [source], fingerprints: [expected])
        precondition(changed == nil, "Changed bytes are rehashed")
        try bytes.write(to: source)
        let fresh = try await verifier.match(candidates: [source], fingerprints: [expected])
        precondition(fresh?.isAvailable == true, "Restored correct bytes can match again")
        try FileManager.default.removeItem(at: source)
        precondition(fresh?.isAvailable == false, "Deleted or evicted file is not available offline")
        precondition(CatalogLocalFileStamp.read(URL(string: "https://example.invalid/video.mp4")!) == nil, "Remote URLs are never probed or downloaded")
        print("PASS: 10 local-video identity/reuse checks; no media copies or network")
    }
}
