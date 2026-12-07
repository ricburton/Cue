import CryptoKit
import Darwin
import Foundation

/// Immutable, content-addressed copies outside iCloud and the purgeable cache.
nonisolated struct MusicBackupRecord: Codable, Equatable, Sendable {
    let id: String
    let title: String
    let sourceStamp: String
    let sha256: String
    let bytes: Int64
    let filename: String
    let verifiedAt: Date
}

nonisolated enum MusicBackupError: LocalizedError {
    case storage, unavailable, changed, corrupt
    var errorDescription: String? {
        switch self {
        case .storage: return "More free space is needed. Cue keeps at least 5 GB free."
        case .unavailable: return "The original has not downloaded from iCloud. Check iCloud and retry."
        case .changed: return "The original changed during backup. Retry to save its new version."
        case .corrupt: return "The copy failed verification. Retry to download it again."
        }
    }
}

nonisolated enum MusicBackupStore {
    static let reserve: Int64 = 5 * 1_024 * 1_024 * 1_024

    static func stamp(_ url: URL) -> String? {
        var info = stat()
        guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return "\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
    }

    static func available(_ root: URL) -> Int64 {
        // Do not count purgeable iCloud originals as free space.
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: root.path)
        return (attrs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
    }

    static func requireSpace(_ bytes: Int64, at root: URL) throws {
        guard available(root) >= max(0, bytes) + reserve else { throw MusicBackupError.storage }
    }

    static func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let chunk = try handle.read(upToCount: 4 * 1_024 * 1_024), !chunk.isEmpty {
            try Task.checkCancellation()
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func valid(_ record: MusicBackupRecord, root: URL, full: Bool = false) -> Bool {
        let url = root.appendingPathComponent(record.filename)
        var info = stat()
        guard record.filename == URL(fileURLWithPath: record.filename).lastPathComponent,
              lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & 0x4000_0000 == 0, info.st_size == record.bytes else { return false }
        return !full || (try? hash(url)) == record.sha256
    }

    /// APFS clones retain independent local bytes without allocating a second full copy.
    /// The source and destination are hashed before the manifest can claim success.
    static func copy(_ source: URL, root: URL, id: String, title: String,
                     sourceStamp: String, expectedSHA: String? = nil) throws -> MusicBackupRecord {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let before = stamp(source) else { throw MusicBackupError.unavailable }
        var info = stat()
        guard stat(source.path, &info) == 0, info.st_flags & 0x4000_0000 == 0 else { throw MusicBackupError.unavailable }
        let digest = try hash(source)
        if let expectedSHA, digest != expectedSHA { throw MusicBackupError.corrupt }
        let ext = source.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        let filename = digest + (ext.isEmpty ? ".media" : "." + ext)
        let destination = root.appendingPathComponent(filename)
        let record = MusicBackupRecord(id: id, title: title, sourceStamp: sourceStamp,
                                       sha256: digest, bytes: Int64(info.st_size), filename: filename, verifiedAt: Date())
        if valid(record, root: root, full: true) {
            guard stamp(source) == before else { throw MusicBackupError.changed }
            return record
        }
        let temporary = root.appendingPathComponent(UUID().uuidString + ".partial")
        defer { try? FileManager.default.removeItem(at: temporary) }
        if clonefile(source.path, temporary.path, 0) != 0 {
            try requireSpace(Int64(info.st_size), at: root)
            try FileManager.default.copyItem(at: source, to: temporary)
        }
        guard stamp(source) == before else { throw MusicBackupError.changed }
        guard try hash(temporary) == digest else { throw MusicBackupError.corrupt }
        // Atomic replacement keeps a previously verified copy intact on interruption.
        guard rename(temporary.path, destination.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return record
    }
}
