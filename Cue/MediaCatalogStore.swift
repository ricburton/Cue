import Foundation
import Combine
import UIKit

@MainActor
final class MediaCatalogStore: ObservableObject {
    static let shared = MediaCatalogStore()
    @Published private(set) var items: [CatalogMediaItem] = []
    @Published var requestedPlaybackID: String?
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasCompletedInitialRefresh = false
    @Published private(set) var message: String?
    @Published private(set) var availableUpdates: [String: CatalogMediaItem] = [:]
    private var savedSubscription: AnyCancellable?
    private let snapshotURL: URL
    private var didStart = false

    static var allowsLocalhost: Bool {
        #if targetEnvironment(simulator) && DEBUG
        return true
        #else
        return false
        #endif
    }

    static var endpoint: URL? {
        #if targetEnvironment(simulator) && DEBUG
        if let override = ProcessInfo.processInfo.environment["CUE_CATALOG_URL"] { return URL(string: override) }
        #endif
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CueCatalogURL") as? String,
              !value.isEmpty, !value.contains("$("), let url = URL(string: value) else { return nil }
        return url
    }

    private init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SharedLibrary", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        snapshotURL = directory.appendingPathComponent("catalog.json")
        if let data = try? Data(contentsOf: snapshotURL),
           let snapshot = try? CatalogLibrarySnapshot.decode(data, allowLocalhost: Self.allowsLocalhost) {
            items = snapshot.catalog.items
            availableUpdates = Dictionary(uniqueKeysWithValues: snapshot.pendingUpdates.map { ($0.id, $0) })
        } else if let url = Bundle.main.url(forResource: "InitialMediaCatalog", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let snapshot = try? CatalogLibrarySnapshot.decode(data, allowLocalhost: false) {
            // Metadata only: launch never starts a media download.
            items = snapshot.catalog.items
        }
        savedSubscription = CatalogMediaTransfer.shared.$savedItems.sink { [weak self] saved in
            self?.reconcileSavedItems(saved)
        }
    }

    private func reconcileSavedItems(_ saved: [CatalogMediaItem]) {
        let snapshot = CatalogLibrarySnapshot(catalog: MediaCatalog(schemaVersion: 1, version: "local", items: items),
                                               pendingUpdates: Array(availableUpdates.values))
            .reconcilingSavedItems(saved)
        let updates = Dictionary(uniqueKeysWithValues: snapshot.pendingUpdates.map { ($0.id, $0) })
        guard snapshot.catalog.items != items || updates != availableUpdates else { return }
        availableUpdates = updates
        items = snapshot.catalog.items
        try? JSONEncoder().encode(snapshot).write(to: snapshotURL, options: .atomic)
    }

    func start() async {
        guard !didStart else { return }
        didStart = true
        CatalogLocalVideos.shared.reconcile(items)
        await refresh()
    }

    func refresh() async {
        guard !isRefreshing else { return }
        defer {
            hasCompletedInitialRefresh = true
            CatalogLocalVideos.shared.reconcile(items)
        }
        guard let endpoint = Self.endpoint,
              CatalogMediaItem.isAllowed(endpoint, allowLocalhost: Self.allowsLocalhost) else {
            message = "The shared library is not connected in this build. Your imported media is still available."
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            var request = URLRequest(url: endpoint, cachePolicy: .reloadRevalidatingCacheData, timeoutInterval: 30)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("ios", forHTTPHeaderField: "X-Cue-Client")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  data.count <= 10 * 1_024 * 1_024 else { throw CatalogValidationError.invalidCatalog }
            let catalog = try JSONDecoder().decode(MediaCatalog.self, from: data)
            try catalog.validate(allowLocalhost: Self.allowsLocalhost)
            // Retain removed entries in the local catalog: a publisher update must not
            // make a previously saved mix disappear from the user's offline library.
            var updates = availableUpdates
            let incoming = catalog.items.map { item -> CatalogMediaItem in
                if let old = items.first(where: { $0.id == item.id && $0.sha256 != item.sha256 }),
                   CatalogMediaTransfer.shared.localURL(for: old) != nil,
                   CatalogMediaTransfer.shared.localURL(for: item) == nil {
                    updates[item.id] = item
                    return old // Keep the playable saved version until its replacement is complete.
                }
                updates.removeValue(forKey: item.id)
                return item
            }
            // A mix the publisher withdrew stays listed only while it's playable offline; unsaved
            // ones would just fail to stream. Until the saved inventory is restored nothing is
            // known to be unsaved, so keep everything then.
            let currentIDs = Set(catalog.items.map(\.id))
            // Videos can also be saved as a Photos original, known only after local discovery.
            let inventoryReady = CatalogMediaTransfer.shared.hasRestoredSavedInventory
            let discoveryReady = CatalogLocalVideos.shared.isSettled
            let retained = items.filter {
                guard !currentIDs.contains($0.id) else { return false }
                if !inventoryReady || ($0.kind == .video && !discoveryReady) { return true }
                return CatalogMediaTransfer.shared.localURL(for: $0) != nil
            }
            let merged = MediaCatalog(schemaVersion: 1, version: catalog.version, items: incoming + retained)
            let snapshot = CatalogLibrarySnapshot(catalog: merged, pendingUpdates: Array(updates.values))
            try JSONEncoder().encode(snapshot).write(to: snapshotURL, options: .atomic)
            availableUpdates = updates
            items = merged.items
            message = nil
        } catch {
            message = items.isEmpty ? "Could not load the shared library. \(error.localizedDescription)" : "Showing your saved catalog. \(error.localizedDescription)"
        }
    }

    func item(libraryID: String) -> CatalogMediaItem? { items.first { $0.libraryID == libraryID } }
}

extension CatalogMediaItem {
    var videoItem: VideoItem {
        VideoItem(id: libraryID, name: title, url: url, thumbnail: nil, duration: duration, catalogItem: self)
    }
    var audioFile: AudioFile {
        AudioFile(id: libraryID, title: title, artist: artist, duration: duration,
                  fileBookmarkData: Data(), sourceType: .catalog, importedAt: Date(timeIntervalSince1970: 0),
                  artworkData: nil, catalogItem: self)
    }
}
