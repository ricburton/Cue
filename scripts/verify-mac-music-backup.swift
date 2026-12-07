import Foundation
@main struct Tests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.m4a")
        let backup = root.appendingPathComponent("backup")
        let payload = Data((0..<32768).map { UInt8($0 % 255) })
        try payload.write(to: source)
        let stamp = MusicBackupStore.stamp(source)!
        let record = try MusicBackupStore.copy(source, root: backup, id: "mix", title: "Mix", sourceStamp: stamp)
        precondition(MusicBackupStore.valid(record, root: backup, full: true))
        let second = try MusicBackupStore.copy(source, root: backup, id: "same bytes", title: "Duplicate", sourceStamp: stamp)
        precondition(record.filename == second.filename)
        let count = try fm.contentsOfDirectory(atPath: backup.path).count
        precondition(count == 1)
        // APFS copy is independent after the source is overwritten and deleted.
        try Data("changed original".utf8).write(to: source, options: .atomic)
        precondition(MusicBackupStore.stamp(source) != stamp)
        try fm.removeItem(at: source)
        precondition(MusicBackupStore.valid(record, root: backup, full: true))
        // An interrupted or corrupt destination cannot be marked verified.
        let dest = backup.appendingPathComponent(record.filename)
        var corrupt = payload
        corrupt[0] = 255
        try corrupt.write(to: dest)
        precondition(!MusicBackupStore.valid(record, root: backup, full: true))
        try payload.write(to: source)
        let repaired = try MusicBackupStore.copy(source, root: backup, id: "mix", title: "Mix", sourceStamp: MusicBackupStore.stamp(source)!)
        precondition(MusicBackupStore.valid(repaired, root: backup, full: true))
        do {
            _ = try MusicBackupStore.copy(source, root: backup, id: "bad", title: "Bad", sourceStamp: stamp, expectedSHA: String(repeating: "0", count: 64))
            fatalError("Expected checksum rejection")
        } catch MusicBackupError.corrupt {}
        do {
            try MusicBackupStore.requireSpace(Int64.max / 2, at: root)
            fatalError("Expected storage guard")
        } catch MusicBackupError.storage {}
        let partials = try fm.contentsOfDirectory(atPath: backup.path).filter { $0.hasSuffix(".partial") }
        precondition(partials.isEmpty)
        print("PASS: verified copy, deduplication, source independence, corruption repair, checksum rejection, free-space guard, atomic cleanup")
    }
}
