import CryptoKit
import Foundation
import ImageIO

/// Disposable artwork only. Saved media and the shared-library snapshot live elsewhere.
actor CatalogArtworkCache {
    static let shared = CatalogArtworkCache()

    nonisolated struct Limits: Sendable {
        var imageBytes = 2 * 1_024 * 1_024
        var memoryEntries = 16
        var memoryBytes = 8 * 1_024 * 1_024
        var diskEntries = 64
        var diskBytes = 20 * 1_024 * 1_024
        var concurrentLoads = 4
    }

    typealias Loader = @Sendable (URL, Int) async throws -> Data

    private struct MemoryEntry {
        let data: Data
        var access: UInt64
    }

    private struct DiskEntry {
        let byteCount: Int
        var access: Date
    }

    private let directory: URL
    private let limits: Limits
    private let loader: Loader
    private var preparedDisk = false
    private var disk: [String: DiskEntry] = [:]
    private var diskBytes = 0
    private var memory: [String: MemoryEntry] = [:]
    private var memoryBytes = 0
    private var access: UInt64 = 0
    private var inFlight: [String: Task<Data?, Never>] = [:]
    private var activeLoads = 0
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []

    /// Injection keeps verification isolated from the app's real cache and network.
    init(directory: URL? = nil, limits: Limits = Limits(), loader: Loader? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CatalogArtwork-v1", isDirectory: true)
        self.limits = limits
        self.loader = loader ?? { url, maximumBytes in
            try await Self.download(url, maximumBytes: maximumBytes)
        }
    }

    /// Called on demand by visible rows; there is deliberately no catalog prefetch API.
    func data(for item: CatalogMediaItem) async -> Data? {
        guard !Task.isCancelled, let url = item.artworkURL,
              CatalogMediaItem.isAllowed(url, allowLocalhost: false), limits.imageBytes > 0 else { return nil }
        let key = Self.key(url: url, sha256: item.sha256)
        prepareDiskIfNeeded()
        access &+= 1
        if var entry = memory[key] {
            entry.access = access
            memory[key] = entry
            touchDisk(key)
            return entry.data
        }
        if let cached = readDisk(key) {
            remember(cached, key: key)
            return cached
        }
        if let task = inFlight[key] { return await task.value }

        // A disappearing row does not cancel a small request shared with other rows.
        // Only this task owns cleanup, so a late waiter cannot remove a replacement.
        let task = Task { await fetch(url: url, key: key) }
        inFlight[key] = task
        return await task.value
    }

    private func fetch(url: URL, key: String) async -> Data? {
        defer { inFlight.removeValue(forKey: key) }
        await acquireLoadSlot()
        defer { releaseLoadSlot() }
        guard let data = try? await loader(url, limits.imageBytes), valid(data) else { return nil }
        remember(data, key: key)
        writeDisk(data, key: key)
        return data
    }

    private func acquireLoadSlot() async {
        if activeLoads < max(1, limits.concurrentLoads) {
            activeLoads += 1
        } else {
            await withCheckedContinuation { loadWaiters.append($0) }
        }
    }

    private func releaseLoadSlot() {
        if loadWaiters.isEmpty { activeLoads -= 1 }
        else { loadWaiters.removeFirst().resume() }
    }

    private nonisolated static func key(url: URL, sha256: String) -> String {
        // The separator cannot occur in URL.absoluteString or a catalog SHA-256.
        let identity = Data((url.absoluteString + "\0" + sha256).utf8)
        return SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
    }

    private func path(_ key: String) -> URL { directory.appendingPathComponent(key + ".art") }

    private func valid(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= limits.imageBytes,
              let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(image) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0,
              CGImageSourceGetStatus(image) == .statusComplete else { return false }
        // A readable header alone does not make usable artwork. Decode a bounded
        // thumbnail so truncated or damaged images are retried instead of cached.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(image, 0, options as CFDictionary) != nil
    }

    private func remember(_ data: Data, key: String) {
        guard limits.memoryEntries > 0, data.count <= limits.memoryBytes else { return }
        access &+= 1
        if let old = memory.removeValue(forKey: key) { memoryBytes -= old.data.count }
        memory[key] = MemoryEntry(data: data, access: access)
        memoryBytes += data.count
        while memory.count > limits.memoryEntries || memoryBytes > limits.memoryBytes {
            guard let oldest = memory.min(by: { $0.value.access < $1.value.access }) else { break }
            memoryBytes -= oldest.value.data.count
            memory.removeValue(forKey: oldest.key)
        }
    }

    /// One directory inventory per cache lifetime, on this actor rather than MainActor.
    private func prepareDiskIfNeeded() {
        guard !preparedDisk else { return }
        preparedDisk = true
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        for file in files where file.pathExtension == "art" {
            let key = file.deletingPathExtension().lastPathComponent
            guard key.count == 64, key.allSatisfy({ "0123456789abcdef".contains($0) }) else { continue }
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  values.isSymbolicLink != true, let bytes = values.fileSize,
                  bytes > 0, bytes <= limits.imageBytes else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            disk[key] = DiskEntry(byteCount: bytes, access: values.contentModificationDate ?? .distantPast)
            diskBytes += bytes
        }
        trimDisk()
    }

    private func readDisk(_ key: String) -> Data? {
        guard disk[key] != nil else { return nil }
        do {
            let handle = try FileHandle(forReadingFrom: path(key))
            defer { try? handle.close() }
            // Bound the actual read too, even if an outside process changed the file.
            guard let data = try handle.read(upToCount: limits.imageBytes + 1), valid(data) else {
                removeDisk(key)
                return nil
            }
            touchDisk(key)
            return data
        } catch {
            removeDisk(key)
            return nil
        }
    }

    private func touchDisk(_ key: String) {
        guard var entry = disk[key] else { return }
        entry.access = Date()
        disk[key] = entry
        try? FileManager.default.setAttributes([.modificationDate: entry.access], ofItemAtPath: path(key).path)
    }

    private func writeDisk(_ data: Data, key: String) {
        guard limits.diskEntries > 0, data.count <= limits.diskBytes else { return }
        do {
            try data.write(to: path(key), options: .atomic)
            if let old = disk[key] { diskBytes -= old.byteCount }
            disk[key] = DiskEntry(byteCount: data.count, access: Date())
            diskBytes += data.count
            trimDisk()
        } catch {
            // Artwork still works in memory when Caches is unavailable or full.
        }
    }

    private func trimDisk() {
        for entry in disk.sorted(by: { $0.value.access < $1.value.access }) {
            guard disk.count > max(0, limits.diskEntries) || diskBytes > max(0, limits.diskBytes) else { break }
            removeDisk(entry.key)
        }
    }

    private func removeDisk(_ key: String) {
        do {
            if FileManager.default.fileExists(atPath: path(key).path) { try FileManager.default.removeItem(at: path(key)) }
            if let old = disk.removeValue(forKey: key) { diskBytes -= old.byteCount }
        } catch {
            // Keep accounting for a file that could not be removed.
        }
    }

    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        return URLSession(configuration: configuration)
    }()

    private nonisolated static func download(_ url: URL, maximumBytes: Int) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              let finalURL = response.url, CatalogMediaItem.isAllowed(finalURL, allowLocalhost: false),
              response.mimeType?.lowercased().hasPrefix("image/") == true,
              response.expectedContentLength <= Int64(maximumBytes) else { throw URLError(.badServerResponse) }
        var data = Data()
        data.reserveCapacity(min(maximumBytes, max(0, Int(response.expectedContentLength))))
        for try await byte in bytes {
            guard data.count < maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}
