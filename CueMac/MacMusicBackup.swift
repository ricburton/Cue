import AppKit
import AVFoundation
import Combine
import Foundation
import Photos
import SwiftUI

@MainActor
final class MacMusicBackup: ObservableObject {
    static let shared = MacMusicBackup()
    nonisolated static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MusicBackup", isDirectory: true)
    @Published private(set) var records: [String: MusicBackupRecord] = [:]
    @Published private(set) var total = 0
    @Published private(set) var completed = 0
    @Published private(set) var currentTitle: String?
    @Published private(set) var progress: Double?
    @Published private(set) var failures: [String: String] = [:]
    @Published private(set) var isRunning = false
    @Published var enabled = UserDefaults.standard.object(forKey: "macMusicBackupEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "macMusicBackupEnabled")
            if enabled { retry() }
        }
    }
    private weak var library: MacLibrary?
    private var subscriptions: Set<AnyCancellable> = []
    private var verified: Set<String> = []
    private var task: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var rerun = false
    private let manifest = root.appendingPathComponent("manifest.json")

    private init() {
        try? FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: manifest),
           let saved = try? JSONDecoder().decode([String: MusicBackupRecord].self, from: data) { records = saved }
    }

    var status: String {
        if isRunning { return "Backing up \(completed) of \(total)" }
        if !enabled { return "Music backup paused" }
        if !failures.isEmpty { return "\(completed) of \(total) backed up · \(failures.count) need attention" }
        if total == 0 { return "Checking music library…" }
        return "All \(completed) mixes backed up locally"
    }

    func start(library: MacLibrary) {
        guard self.library == nil else { return }
        self.library = library
        library.$fileMixes.combineLatest(library.$photoMixes, library.$verdicts)
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.retry() }.store(in: &subscriptions)
        MacServerCatalog.shared.$items.debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.retry() }.store(in: &subscriptions)
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30 * 60))
                guard !Task.isCancelled else { return }
                self?.retry()
            }
        }
        retry()
    }

    func retry() {
        guard enabled, library != nil else { return }
        guard task == nil else { rerun = true; return }
        task = Task {
            repeat {
                rerun = false
                await run()
            } while rerun && enabled && !Task.isCancelled
            task = nil
        }
    }

    func localURL(for mix: MacMix) -> URL? {
        guard verified.contains(mix.id), let record = records[mix.id],
              MusicBackupStore.valid(record, root: Self.root) else { return nil }
        if case .file(let source) = mix.source,
           let stamp = MusicBackupStore.stamp(source), stamp != record.sourceStamp { return nil }
        if case .server(let item) = mix.source, record.sourceStamp != item.sha256 { return nil }
        return Self.root.appendingPathComponent(record.filename)
    }

    func title(for id: String) -> String {
        library?.mix(withID: id)?.title ?? records[id]?.title ?? MacServerCatalog.shared.item(libraryID: id)?.title ?? id
    }

    private func write() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(records).write(to: manifest, options: .atomic)
    }

    private func report() {
        let snapshot: [String: Any] = ["status": status, "total": total, "completed": completed,
            "currentTitle": currentTitle ?? "", "failures": failures, "enabled": enabled,
            "updatedAt": ISO8601DateFormatter().string(from: Date())]
        if let data = try? JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: Self.root.appendingPathComponent("status.json"), options: .atomic)
        }
    }

    private func run() async {
        guard let library else { return }
        isRunning = true
        defer { currentTitle = nil; progress = nil; isRunning = false; report() }
        await MacServerLibrary.shared.prepareForPlayback()
        // Ignore the shelf's duration filter: every known music file belongs in its backup.
        // Preserve old records when a source disappears, is hidden, or leaves the catalog.
        let locals = (library.fileMixes + library.photoMixes).filter { library.isMusic($0) }
        let server = MacServerCatalog.shared.items.map {
            MacMix(id: $0.libraryID, title: $0.title, duration: $0.duration, source: .server($0), date: nil)
        }
        let candidates = locals.filter { !$0.isInCloud } + server + locals.filter(\.isInCloud)
        total = candidates.count
        completed = 0
        failures = [:]
        // Verify persisted blobs on this launch before using them for playback.
        for (id, record) in records where !verified.contains(id) {
            let valid = await Task.detached(priority: .utility) {
                MusicBackupStore.valid(record, root: Self.root, full: true)
            }.value
            if valid { verified.insert(id) }
        }
        library.objectWillChange.send()
        for (index, mix) in candidates.enumerated() {
            guard enabled, !Task.isCancelled else { return }
            currentTitle = mix.title
            progress = nil
            let stamp: String
            switch mix.source {
            case .file(let url): stamp = MusicBackupStore.stamp(url) ?? "missing"
            case .photos(let id):
                let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
                stamp = "photos:\(id):\(asset?.modificationDate?.timeIntervalSince1970 ?? 0)"
            case .server(let item): stamp = item.sha256
            }
            if let record = records[mix.id], verified.contains(mix.id), record.sourceStamp == stamp,
               MusicBackupStore.valid(record, root: Self.root) {
                completed += 1
                report()
                continue
            }
            report()
            do {
                let source = try await sourceURL(for: mix)
                let root = Self.root
                let record = try await Task.detached(priority: .utility) {
                    try MusicBackupStore.copy(source, root: root, id: mix.id, title: mix.title,
                                              sourceStamp: stamp)
                }.value
                let previous = records[mix.id]
                records[mix.id] = record
                do { try write() }
                catch { records[mix.id] = previous; throw error }
                verified.insert(mix.id)
                library.objectWillChange.send()
                completed += 1
            } catch {
                failures[mix.id] = error.localizedDescription
                macLog.error("Music backup: \(mix.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
                if case MusicBackupError.storage = error {
                    // Leave remaining sources untouched until more space is available.
                    for remaining in candidates.dropFirst(index + 1) {
                        failures[remaining.id] = MusicBackupError.storage.localizedDescription
                    }
                    return
                }
            }
            report()
        }
    }

    private func sourceURL(for mix: MacMix) async throws -> URL {
        switch mix.source {
        case .file(let url):
            if MacLibrary.isDataless(url) {
                let size = Int64((try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
                try MusicBackupStore.requireSpace(size, at: Self.root)
                try FileManager.default.startDownloadingUbiquitousItem(at: url)
                let deadline = Date().addingTimeInterval(90)
                while MacLibrary.isDataless(url) {
                    guard Date() < deadline else { throw MusicBackupError.unavailable }
                    if let error = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey]).ubiquitousItemDownloadingError { throw error }
                    try await Task.sleep(for: .seconds(1))
                }
            }
            return url
        case .photos(let id):
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
                  let url = await PhotosVideoURLRequest.load(asset, networkAllowed: true, timeout: 120) else {
                throw MusicBackupError.unavailable
            }
            return url
        case .server(let item):
            let transfer = CatalogMediaTransfer.shared
            if let url = transfer.localURL(for: item) { return url }
            try MusicBackupStore.requireSpace(item.byteSize, at: Self.root)
            transfer.startSaving(item)
            let deadline = Date().addingTimeInterval(30 * 60)
            while Date() < deadline {
                if let url = transfer.localURL(for: item) { return url }
                if let state = transfer.state(for: item) {
                    progress = state.progress
                    if state.phase == .failed {
                        throw NSError(domain: "CueMusicBackup", code: 1,
                                      userInfo: [NSLocalizedDescriptionKey: state.errorMessage ?? "The download failed."])
                    }
                }
                try await Task.sleep(for: .seconds(1))
            }
            throw MusicBackupError.unavailable
        }
    }
}

struct MacMusicBackupView: View {
    @ObservedObject private var backup = MacMusicBackup.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Local Music Backup").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Toggle("Automatically back up all Cue music", isOn: $backup.enabled)
            Text(backup.status).font(.headline).accessibilityIdentifier("musicBackup.status")
            if let title = backup.currentTitle {
                Text(title).lineLimit(2)
                if let progress = backup.progress { ProgressView(value: progress) }
                else { ProgressView() }
            }
            Text("Cue keeps verified copies of your music on this Mac, including iCloud mixes and the Cue server library. Backups resume when Cue opens. Pausing finishes the current mix.")
                .foregroundStyle(.secondary)
            Text("Spotify streaming tracks cannot be exported into this backup.")
                .font(.callout).foregroundStyle(.secondary)
            if !backup.failures.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(backup.failures.keys.sorted(), id: \.self) { title in
                            VStack(alignment: .leading) {
                                Text(backup.title(for: title)).fontWeight(.medium)
                                Text(backup.failures[title] ?? "").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 170)
            }
            HStack {
                Button("Retry Backup") { backup.enabled = true; backup.retry() }.disabled(backup.isRunning)
                Button("Show Backup Files") { NSWorkspace.shared.open(MacMusicBackup.root) }
            }
        }.padding(24).frame(width: 540)
    }
}
