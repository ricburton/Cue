import Foundation

@main
struct LibraryChecks {
    static func main() {
        func item(_ id: String, _ kind: CatalogMediaItem.Kind, _ title: String,
                  sha: String = "a", artist: String? = nil, bytes: Int64 = 1_024) -> CatalogMediaItem {
            CatalogMediaItem(id: id, kind: kind, title: title, artist: artist,
                             duration: 60, byteSize: bytes, sha256: String(repeating: sha, count: 64),
                             url: URL(string: "https://example.com/\(id).mp4")!, artworkURL: nil,
                             mimeType: kind == .audio ? "audio/mp4" : "video/mp4",
                             fileExtension: "mp4", version: sha)
        }
        let audio = item("audio", .audio, "Night Drive", artist: "Alice")
        let video = item("video", .video, "Morning Light", sha: "b")
        let latestAudio = item("audio", .audio, "Night Drive", sha: "c")
        let latestVideo = item("video", .video, "Morning Light", sha: "d")
        let library = [audio, video]
        let updates = ["audio": latestAudio, "video": latestVideo]
        var checked = 0
        func check(_ condition: Bool, _ description: String) {
            precondition(condition, description)
            checked += 1
        }
        func state(_ items: [CatalogMediaItem] = [], saved: [CatalogMediaItem] = [],
                   filter: CatalogLibraryFilter = .all, search: String = "",
                   refreshing: Bool = false, completed: Bool = true,
                   error: Bool = false, inventoryReady: Bool = true) -> CatalogLibraryPresentation {
            CatalogLibraryPresentation(items: items, updates: updates, savedItems: saved,
                                       filter: filter, search: search, isRefreshing: refreshing,
                                       hasCompletedInitialRefresh: completed, hasRefreshError: error,
                                       hasRestoredSavedInventory: inventoryReady)
        }
        check(state(completed: false).emptyState == .loading, "Initial render must not flash empty")
        check(state(refreshing: true).emptyState == .loading, "Cold refresh shows loading")
        check(state(error: true).emptyState == .unavailable, "Failed cold launch remains actionable")
        check(state().emptyState == .empty, "Successful empty catalog differs from unavailable")
        let warm = state(library, refreshing: true, error: true)
        check(warm.items == library && warm.emptyState == nil, "Warm refresh/error preserves rows and order")
        check(state(library, filter: .saved, refreshing: true).emptyState == .noSaved,
              "Warm refresh must not hide filtered Saved empty state")
        check(state([audio], filter: .video, refreshing: true).emptyState == .noKind(.video),
              "Warm refresh preserves media filter empty state")
        let search = state(library, search: "  ALICE\n", refreshing: true)
        check(search.items == [audio], "Search trims whitespace and matches artist case insensitively")
        check(search.updates == [latestAudio], "Pending versions follow visible search results")
        check(state(library, search: " missing ").emptyState == .noMatches("missing"),
              "Search empty state retains the normalized query")
        let audioOnly = state(library, filter: .audio)
        check(audioOnly.items == [audio] && audioOnly.updates == [latestAudio], "Audio filters rows and updates")
        let videoOnly = state(library, filter: .video)
        check(videoOnly.items == [video] && videoOnly.updates == [latestVideo], "Video filters rows and updates")
        let saved = state(library, saved: [audio], filter: .saved, error: true)
        check(saved.items == [audio] && saved.updates == [latestAudio], "Saved old version remains usable with pending update")
        check(state([latestAudio], saved: [audio], filter: .saved).items.isEmpty,
              "Stable ID alone must never mark unverified replacement saved")
        check(state([latestAudio], saved: [audio, latestAudio], filter: .saved).items == [latestAudio],
              "Verified replacement is saved by exact SHA")
        check(state(library, saved: [audio], filter: .saved, search: "Morning").emptyState == .noMatches("Morning"),
              "Search respects Saved filter")
        check(audio.libraryID == latestAudio.libraryID, "Content replacement preserves stable playback/heart identity")
        let changedSize = item("audio", .audio, "Night Drive", bytes: 2_048)
        check(state([changedSize], saved: [audio], filter: .saved).items.isEmpty,
              "Same SHA with inconsistent declared byte size must not appear saved")
        check(state(library, filter: .saved, inventoryReady: false).emptyState == .loadingSaved,
              "Saved emptiness waits for initial local inventory verification")
        check(state(library, filter: .saved, search: "Night", inventoryReady: false).emptyState == .loadingSaved,
              "Saved search cannot announce no matches before inventory is ready")
        check(state(library, saved: [audio], filter: .saved, inventoryReady: false).items == [audio],
              "Already verified rows remain usable while other inventory is checked")
        print("PASS: \(checked) library presentation checks (cold/warm/error/filter/search/exact-version saving).")
    }
}
