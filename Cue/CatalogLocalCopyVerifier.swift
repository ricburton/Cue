import Foundation
import CryptoKit
import Darwin

nonisolated struct CatalogFileFingerprint: Codable, Hashable, Sendable {
    let sha256: String
    let byteSize: Int64
}

/// Includes inode and change time, so replacing a file or restoring its mtime
/// cannot silently retain an earlier verification result.
nonisolated struct CatalogLocalFileStamp: Codable, Equatable, Sendable {
    let size: Int64
    let inode: UInt64
    let device: Int32
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64
    let changedSeconds: Int64
    let changedNanoseconds: Int64

    static func read(_ url: URL) -> Self? {
        guard url.isFileURL else { return nil }
        var value = stat()
        guard lstat(url.path, &value) == 0, value.st_mode & S_IFMT == S_IFREG else { return nil }
        return Self(size: value.st_size, inode: value.st_ino, device: value.st_dev,
                    modifiedSeconds: Int64(value.st_mtimespec.tv_sec), modifiedNanoseconds: Int64(value.st_mtimespec.tv_nsec),
                    changedSeconds: Int64(value.st_ctimespec.tv_sec), changedNanoseconds: Int64(value.st_ctimespec.tv_nsec))
    }
}

nonisolated struct CatalogVerifiedLocalCopy: Codable, Sendable {
    let url: URL
    let stamp: CatalogLocalFileStamp
    let fingerprint: CatalogFileFingerprint
    var isAvailable: Bool { CatalogLocalFileStamp.read(url) == stamp }
}

/// Reads existing bytes in place. Never copies, exports, removes or downloads media.
actor CatalogLocalCopyVerifier {
    private let cacheURL: URL
    private var cache: [String: CatalogVerifiedLocalCopy]

    init(cacheURL: URL) {
        self.cacheURL = cacheURL
        cache = (try? JSONDecoder().decode([String: CatalogVerifiedLocalCopy].self,
                                          from: Data(contentsOf: cacheURL))) ?? [:]
    }

    func match(candidates: [URL], fingerprints: Set<CatalogFileFingerprint>) throws -> CatalogVerifiedLocalCopy? {
        let sizes = Set(fingerprints.map(\.byteSize))
        for candidate in candidates {
            try Task.checkCancellation()
            let url = candidate.standardizedFileURL.resolvingSymlinksInPath()
            guard let before = CatalogLocalFileStamp.read(url), before.size > 0, sizes.contains(before.size) else { continue }
            if let verified = cache[url.path], verified.stamp == before {
                if fingerprints.contains(verified.fingerprint) { return verified }
                continue
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hash = SHA256()
            while let data = try file.read(upToCount: 4 * 1_024 * 1_024), !data.isEmpty {
                try Task.checkCancellation()
                hash.update(data: data)
            }
            guard CatalogLocalFileStamp.read(url) == before else { continue }
            let fingerprint = CatalogFileFingerprint(sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), byteSize: before.size)
            let verified = CatalogVerifiedLocalCopy(url: url, stamp: before, fingerprint: fingerprint)
            cache[url.path] = verified
            if cache.count > 256 { cache = [url.path: verified] }
            try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(cache).write(to: cacheURL, options: .atomic)
            if fingerprints.contains(fingerprint) { return verified }
        }
        return nil
    }
}
