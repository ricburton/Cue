//
//  MacServerCatalog.swift
//  CueMac
//
//  The public Cue music server catalog (the Mac counterpart of the iOS
//  `MediaCatalogStore`). The last validated catalog is persisted atomically so the
//  library works offline; a refresh never blocks launch and never starts a download.
//

import Combine
import Foundation
import OSLog

let serverLog = Logger(subsystem: "Cue.Mac", category: "Server")

@MainActor
final class MacServerCatalog: ObservableObject {
    static let shared = MacServerCatalog()

    /// Same value as `CUE_CATALOG_URL` in Config/Shared.xcconfig (the Mac Info.plist is generated).
    static let defaultEndpoint = URL(string: "https://cue-personal-library.robotics-news.workers.dev/cue/catalog.json")!

    static var endpoint: URL {
        if let value = Bundle.main.object(forInfoDictionaryKey: "CueCatalogURL") as? String,
           !value.isEmpty, !value.contains("$("), let url = URL(string: value) {
            return url
        }
        return defaultEndpoint
    }

    @Published private(set) var items: [CatalogMediaItem] = []
    @Published private(set) var isRefreshing = false
    /// Why the last refresh failed, if it did (the saved catalog is still in use).
    @Published private(set) var lastError: String?
    /// Newer versions waiting to finish saving before they replace a saved version.
    private var pendingUpdates: [String: CatalogMediaItem] = [:]
    private let snapshotURL: URL
    private var savedSubscription: AnyCancellable?

    private init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SharedLibrary", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        snapshotURL = directory.appendingPathComponent("catalog.json")
        if let data = try? Data(contentsOf: snapshotURL),
           let snapshot = try? CatalogLibrarySnapshot.decode(data, allowLocalhost: false) {
            items = snapshot.catalog.items
            pendingUpdates = Dictionary(uniqueKeysWithValues: snapshot.pendingUpdates.map { ($0.id, $0) })
            serverLog.info("Loaded saved catalog: \(snapshot.catalog.items.count) items")
        } else if let url = Bundle.main.url(forResource: "InitialMediaCatalog", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let snapshot = try? CatalogLibrarySnapshot.decode(data, allowLocalhost: false) {
            // Metadata only: nothing downloads until a mix is played.
            items = snapshot.catalog.items
            serverLog.info("Loaded bundled catalog: \(snapshot.catalog.items.count) items")
        }
    }

    func item(libraryID: String) -> CatalogMediaItem? { items.first { $0.libraryID == libraryID } }

    /// Keeps a version whose download finished reachable after a refresh replaced its metadata.
    func track(savedItems publisher: Published<[CatalogMediaItem]>.Publisher) {
        savedSubscription = publisher.sink { [weak self] saved in self?.reconcileSavedItems(saved) }
    }

    private func reconcileSavedItems(_ saved: [CatalogMediaItem]) {
        let snapshot = CatalogLibrarySnapshot(catalog: MediaCatalog(schemaVersion: 1, version: "local", items: items),
                                              pendingUpdates: Array(pendingUpdates.values))
            .reconcilingSavedItems(saved)
        let updates = Dictionary(uniqueKeysWithValues: snapshot.pendingUpdates.map { ($0.id, $0) })
        guard snapshot.catalog.items != items || updates != pendingUpdates else { return }
        pendingUpdates = updates
        items = snapshot.catalog.items
        write(snapshot)
    }

    /// Fetches and validates the catalog. On failure the saved catalog stays in use.
    /// `isSaved` says whether a version is playable from this Mac without the server.
    func refresh(isSaved: (CatalogMediaItem) -> Bool) async {
        guard !isRefreshing else { return }
        let endpoint = Self.endpoint
        guard CatalogMediaItem.isAllowed(endpoint, allowLocalhost: false) else {
            lastError = "The shared library address is invalid."
            serverLog.error("Catalog URL is not an allowed HTTPS URL")
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            var request = URLRequest(url: endpoint, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 30)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("macos", forHTTPHeaderField: "X-Cue-Client")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard response.statusCode == 200 else {
                throw NSError(domain: "Cue.Catalog", code: response.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: "The server returned HTTP \(response.statusCode)."])
            }
            guard data.count <= 10 * 1_024 * 1_024 else { throw CatalogValidationError.invalidCatalog }
            let catalog = try JSONDecoder().decode(MediaCatalog.self, from: data)
            try catalog.validate(allowLocalhost: false)

            var updates = pendingUpdates
            let incoming = catalog.items.map { item -> CatalogMediaItem in
                if let old = items.first(where: { $0.id == item.id && $0.sha256 != item.sha256 }),
                   isSaved(old), !isSaved(item) {
                    updates[item.id] = item
                    return old // Keep the playable saved version until its replacement is saved.
                }
                updates.removeValue(forKey: item.id)
                return item
            }
            // A mix the publisher removed stays listed only while it's playable from this Mac.
            let currentIDs = Set(catalog.items.map(\.id))
            // Verified transfers discovered after launch are restored by reconcileSavedItems.
            let retained = items.filter { !currentIDs.contains($0.id) && isSaved($0) }
            updates = updates.filter { currentIDs.contains($0.key) }
            let merged = MediaCatalog(schemaVersion: 1, version: catalog.version, items: incoming + retained)
            let snapshot = CatalogLibrarySnapshot(catalog: merged, pendingUpdates: Array(updates.values))
            write(snapshot)
            pendingUpdates = updates
            if merged.items != items { items = merged.items }
            lastError = nil
            serverLog.info("Catalog refreshed: \(catalog.items.count) items (\(catalog.items.filter { $0.kind == .audio }.count) audio, \(catalog.items.filter { $0.kind == .video }.count) video), \(retained.count) removed but saved, version \(String(catalog.version.prefix(12)), privacy: .public)")
        } catch {
            lastError = error.localizedDescription
            serverLog.error("Catalog refresh failed, using saved catalog (\(self.items.count) items): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func write(_ snapshot: CatalogLibrarySnapshot) {
        do {
            try JSONEncoder().encode(snapshot).write(to: snapshotURL, options: .atomic)
        } catch {
            serverLog.error("Saving catalog failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
