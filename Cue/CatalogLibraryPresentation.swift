import Foundation

nonisolated enum CatalogLibraryFilter: String, CaseIterable, Identifiable {
    case all = "All", audio = "Audio", video = "Video", saved = "Saved"
    var id: String { rawValue }

    func includes(_ item: CatalogMediaItem, savedItems: [CatalogMediaItem]) -> Bool {
        switch self {
        case .all: return true
        case .audio: return item.kind == .audio
        case .video: return item.kind == .video
        case .saved: return savedItems.contains { $0.hasSameContent(as: item) }
        }
    }
}

/// A warm refresh never replaces usable rows or filtered empty states with a spinner.
nonisolated struct CatalogLibraryPresentation {
    enum EmptyState: Equatable {
        case loading, loadingSaved, unavailable, empty, noSaved, noKind(CatalogLibraryFilter), noMatches(String)
    }

    let items: [CatalogMediaItem]
    let updates: [CatalogMediaItem]
    let emptyState: EmptyState?

    init(items allItems: [CatalogMediaItem], updates: [String: CatalogMediaItem],
         savedItems: [CatalogMediaItem], filter: CatalogLibraryFilter, search: String,
         isRefreshing: Bool, hasCompletedInitialRefresh: Bool, hasRefreshError: Bool,
         hasRestoredSavedInventory: Bool = true) {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        items = allItems.filter { item in
            filter.includes(item, savedItems: savedItems) &&
            (query.isEmpty || (item.title + " " + (item.artist ?? ""))
                .localizedCaseInsensitiveContains(query))
        }
        let visibleIDs = Set(items.map(\.id))
        self.updates = updates.values.filter { visibleIDs.contains($0.id) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        if !items.isEmpty {
            emptyState = nil
        } else if filter == .saved && !hasRestoredSavedInventory {
            emptyState = .loadingSaved
        } else if allItems.isEmpty && (isRefreshing || !hasCompletedInitialRefresh) && !hasRefreshError {
            emptyState = .loading
        } else if allItems.isEmpty && hasRefreshError {
            emptyState = .unavailable
        } else if !query.isEmpty {
            emptyState = .noMatches(query)
        } else if allItems.isEmpty {
            emptyState = .empty
        } else if filter == .saved {
            emptyState = .noSaved
        } else {
            emptyState = .noKind(filter)
        }
    }
}

/// How the Library lists mixes (persisted). Applied after filtering and search.
nonisolated enum CatalogLibrarySort: String, CaseIterable, Identifiable {
    case catalog = "Catalog Order", longest = "Longest", title = "A–Z", unplayed = "Unplayed First"
    var id: String { rawValue }

    /// `hasHistory` says whether a mix has been started (any saved position).
    func apply(_ items: [CatalogMediaItem], hasHistory: (CatalogMediaItem) -> Bool) -> [CatalogMediaItem] {
        switch self {
        case .catalog: return items
        case .longest: return items.enumerated().sorted { ($0.element.duration, -$0.offset) > ($1.element.duration, -$1.offset) }.map(\.element)
        case .title: return items.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .unplayed:
            // Stable: unplayed first, each group in catalog order.
            return items.filter { !hasHistory($0) } + items.filter(hasHistory)
        }
    }
}
