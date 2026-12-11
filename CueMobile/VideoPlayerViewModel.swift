import Combine
import Foundation
import Photos
import UniformTypeIdentifiers

enum VideoDurationFilter: Int, CaseIterable, Identifiable {
    case all = 0, ten = 10, thirty = 30, twoHours = 120
    var id: Self { self }
    var label: String {
        switch self {
        case .all: "All videos"
        case .ten, .thirty: "\(rawValue) min"
        case .twoHours: "2 hours"
        }
    }
    func includes(_ seconds: TimeInterval) -> Bool { self == .all || seconds > Double(rawValue * 60) }
}

nonisolated enum PhotoVideoAssets {
    static func options() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        return options
    }

    static func asset(_ identifier: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: options()).firstObject
    }

    static func resource(for asset: PHAsset) -> PHAssetResource? {
        let resources = PHAssetResource.assetResources(for: asset)
        return resources.first { $0.type == .video } ?? resources.first { $0.type == .fullSizeVideo }
    }
}

private struct PhotoVideoRecord: Codable, Sendable {
    let identifier: String
    let title: String
    let duration: TimeInterval
    let filename: String

    func item(in folder: URL, bytes: Int64) -> VideoItem {
        VideoItem(id: identifier, name: title, url: folder.appendingPathComponent(filename),
                  thumbnail: nil, duration: duration, assetIdentifier: identifier, downloadedBytes: bytes)
    }
}

// PhotoKit delivers chunks serially on its own queue. Closing from Cancel and writing
// from that queue must be synchronized, including when a cancelled request finishes late.
private nonisolated final class OriginalWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private var failure: Error?
    private var count: Int64 = 0

    init(url: URL) throws {
        try Data().write(to: url)
        handle = try FileHandle(forWritingTo: url)
    }

    func append(_ data: Data) throws {
        try lock.withLock {
            if let failure { throw failure }
            guard let handle else { throw CancellationError() }
            do {
                try handle.write(contentsOf: data)
                count += Int64(data.count)
            } catch {
                failure = error
                throw error
            }
        }
    }

    func finish() throws -> Int64 {
        try lock.withLock {
            defer { handle = nil }
            try handle?.close()
            if let failure { throw failure }
            guard count > 0 else { throw CocoaError(.fileReadCorruptFile) }
            return count
        }
    }

    func close() {
        lock.withLock {
            try? handle?.close()
            handle = nil
        }
    }
}

@MainActor
final class VideoPlayerViewModel: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    static let shared = VideoPlayerViewModel()

    @Published private(set) var photos: [VideoItem] = []
    @Published private(set) var saved: [VideoItem] = []
    @Published private(set) var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published private(set) var loading = false
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var storageError: String?

    private struct Transfer {
        let token: UUID
        let request: PHAssetResourceDataRequestID
        let writer: OriginalWriter
        let staging: URL
        let record: PhotoVideoRecord
    }
    private var transfers: [String: Transfer] = [:]
    private var fetchTask: Task<Void, Never>?
    private var observing = false
    private let root: URL = URL.applicationSupportDirectory.appendingPathComponent("PhotoVideoOriginals", isDirectory: true)
    private let legacyKey = "savedVideoIdentifiers"

    private override init() {
        super.init()
        do {
            let files = FileManager.default
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            let folders = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            for folder in folders where folder.lastPathComponent.hasPrefix("pending-") {
                try? files.removeItem(at: folder)
            }
            for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
                do {
                    let data = try Data(contentsOf: folder.appendingPathComponent("metadata.json"))
                    let record = try JSONDecoder().decode(PhotoVideoRecord.self, from: data)
                    guard record.filename.hasPrefix("original."), !record.filename.contains("/") else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    let url = folder.appendingPathComponent(record.filename)
                    let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard attributes.isRegularFile == true, let size = attributes.fileSize, size > 0 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    saved.append(record.item(in: folder, bytes: Int64(size)))
                } catch {
                    storageError = "A saved video is unavailable. You can download its original again from Photos."
                }
            }
            saved.sort { $0.duration > $1.duration }
        } catch {
            storageError = "Couldn’t read saved videos. \(error.localizedDescription)"
        }
    }

    var hasAccess: Bool { access == .authorized || access == .limited }
    var previousSelections: [VideoItem] {
        let ids = Set(UserDefaults.standard.stringArray(forKey: legacyKey) ?? [])
        return photos.filter { ids.contains($0.id) && savedVideo($0.id) == nil }
    }
    var unavailableSelectionCount: Int {
        let previous = Set(UserDefaults.standard.stringArray(forKey: legacyKey) ?? [])
        guard !previous.isEmpty else { return 0 }
        return previous.subtracting(photos.map(\.id)).subtracting(saved.map(\.id)).count
    }
    func savedVideo(_ id: String) -> VideoItem? { saved.first { $0.id == id } }

    var savedBytes: Int64 { saved.reduce(0) { $0 + ($1.downloadedBytes ?? 0) } }

    @discardableResult
    func removeDownload(_ selected: VideoItem) throws -> Int64 {
        guard let stored = savedVideo(selected.id), stored.url == selected.url else {
            throw CocoaError(.fileNoSuchFile)
        }
        let folder = stored.url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
              UUID(uuidString: folder.lastPathComponent) != nil,
              stored.url.lastPathComponent.hasPrefix("original.") else {
            throw CocoaError(.fileWriteNoPermission)
        }
        // Unlink the media first. If that fails, its record and playback entry stay intact.
        try FileManager.default.removeItem(at: stored.url)
        saved.removeAll { $0.url == stored.url }
        try? FileManager.default.removeItem(at: folder)
        return stored.downloadedBytes ?? 0
    }

    func authorize() async {
        _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        refresh()
    }

    func refresh() {
        access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        fetchTask?.cancel()
        guard hasAccess else {
            for id in Array(transfers.keys) { cancel(id) }
            photos = []
            loading = false
            if observing {
                PHPhotoLibrary.shared().unregisterChangeObserver(self)
                observing = false
            }
            return
        }
        if !observing {
            PHPhotoLibrary.shared().register(self)
            observing = true
        }
        loading = photos.isEmpty
        fetchTask = Task {
            let worker = Task.detached(priority: .userInitiated) { Self.fetchCatalog() }
            let rows = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            if access == .limited, !transfers.isEmpty {
                let available = Set(rows.map(\.id))
                for id in Array(transfers.keys) where !available.contains(id) { cancel(id) }
            }
            photos = rows.map { VideoItem(id: $0.id, name: $0.title, url: URL(string: "placeholder://photos")!,
                                          thumbnail: nil, duration: $0.duration, assetIdentifier: $0.id) }
            loading = false
        }
    }

    private nonisolated struct CatalogRow: Sendable {
        let id: String
        let title: String
        let duration: TimeInterval
    }

    private nonisolated static func fetchCatalog() -> [CatalogRow] {
        let options = PhotoVideoAssets.options()
        options.sortDescriptors = [NSSortDescriptor(key: "duration", ascending: false)]
        if #available(iOS 27.0, *) { options.prefetchAssetExtendedMetadata = true }
        let assets = PHAsset.fetchAssets(with: .video, options: options)
        var rows: [CatalogRow] = []
        rows.reserveCapacity(assets.count)
        for index in 0..<assets.count {
            if Task.isCancelled { return [] }
            let asset = assets.object(at: index)
            let filename: String?
            if #available(iOS 27.0, *) { filename = asset.extendedMetadata.originalFilename }
            else { filename = nil }
            let title = filename ?? PhotoVideoAssets.resource(for: asset)?.originalFilename ?? "Video"
            rows.append(CatalogRow(id: asset.localIdentifier, title: title, duration: asset.duration))
        }
        return rows
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in self?.refresh() }
    }

    func download(_ video: VideoItem) {
        let id = video.id
        guard transfers[id] == nil, savedVideo(id) == nil else { return }
        errors[id] = nil
        guard let asset = PhotoVideoAssets.asset(id), let resource = PhotoVideoAssets.resource(for: asset) else {
            errors[id] = "Photos can’t access this original. Check your Photos selection."
            return
        }
        let token = UUID()
        let staging = root.appendingPathComponent("pending-" + token.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let ext = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension ?? "mov"
            let record = PhotoVideoRecord(identifier: id, title: resource.originalFilename,
                                          duration: video.duration, filename: "original." + ext)
            try JSONEncoder().encode(record).write(to: staging.appendingPathComponent("metadata.json"), options: .atomic)
            let writer = try OriginalWriter(url: staging.appendingPathComponent(record.filename))
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            options.progressHandler = { @Sendable fraction in
                Task { @MainActor in
                    guard self.transfers[id]?.token == token else { return }
                    self.progress[id] = fraction
                }
            }
            progress[id] = 0
            let request = PHAssetResourceManager.default().requestData(for: resource, options: options) { @Sendable data in
                do { try writer.append(data) }
                catch {
                    Task { @MainActor in self.fail(id, token: token, error: error) }
                }
            } completionHandler: { @Sendable error in
                Task { @MainActor in self.complete(id, token: token, error: error) }
            }
            transfers[id] = Transfer(token: token, request: request, writer: writer, staging: staging, record: record)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            errors[id] = error.localizedDescription
        }
    }

    func cancel(_ id: String) {
        guard let transfer = transfers.removeValue(forKey: id) else { return }
        PHAssetResourceManager.default().cancelDataRequest(transfer.request)
        transfer.writer.close()
        try? FileManager.default.removeItem(at: transfer.staging)
        progress[id] = nil
    }

    private func fail(_ id: String, token: UUID, error: Error) {
        guard transfers[id]?.token == token else { return }
        cancel(id)
        errors[id] = error.localizedDescription
    }

    private func complete(_ id: String, token: UUID, error: Error?) {
        guard let transfer = transfers[id], transfer.token == token else { return }
        do {
            if let error { throw error }
            let bytes = try transfer.writer.finish()
            let destination = root.appendingPathComponent(token.uuidString, isDirectory: true)
            try FileManager.default.moveItem(at: transfer.staging, to: destination)
            saved.append(transfer.record.item(in: destination, bytes: bytes))
            saved.sort { $0.duration > $1.duration }
            progress[id] = nil
            transfers[id] = nil
        } catch {
            fail(id, token: token, error: error)
        }
    }
}
