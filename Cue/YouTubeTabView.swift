//
//  YouTubeTabView.swift
//  Cue
//
//  YouTube mixes tab with category filters, search, and favorites
//

import SwiftUI
import UIKit

struct YouTubeTabView: View {
    @StateObject private var service = YouTubeService.shared
    @StateObject private var favorites = YouTubeFavoritesManager.shared
    @StateObject private var artistsManager = YouTubeSearchHistoryManager.shared
    @StateObject private var authService = YouTubeAuthService.shared
    @State private var selectedCategory: YouTubeMixCategory = .popularThisMonth
    @State private var thumbnails: [String: UIImage] = [:]
    @State private var isInitialLoad = true

    // Search state
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var searchResults: [YouTubeVideo] = []
    @State private var searchError: String?
    @State private var lastSearchQuery = "" // Track last search to offer "Save Artist"

    // Auth state
    @State private var showAuthView = false

    // View mode: categories, search, myArtists, myLikes, or favorites
    @State private var viewMode: ViewMode = .categories

    @Binding var shouldRestorePlayback: Bool
    @Binding var restoredState: PlaybackState?

    enum ViewMode {
        case categories
        case search
        case myArtists
        case myLikes
        case favorites
    }

    init(shouldRestorePlayback: Binding<Bool> = .constant(false), restoredState: Binding<PlaybackState?> = .constant(nil)) {
        self._shouldRestorePlayback = shouldRestorePlayback
        self._restoredState = restoredState
    }

    private var currentVideos: [YouTubeVideo] {
        switch viewMode {
        case .categories:
            return service.videos[selectedCategory] ?? []
        case .search:
            return searchResults
        case .myArtists:
            return artistsManager.myArtistsVideos
        case .myLikes:
            return authService.likedMixes
        case .favorites:
            return favorites.favorites
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Search bar - ALWAYS at top
                searchBar

                // Mode toggle (Categories / Favorites) - ALWAYS visible
                modeToggle

                // Category picker (only in categories mode) - show even while loading
                if viewMode == .categories {
                    categoryPicker
                }

                // Content area
                ZStack {
                    if viewMode == .search && isSearching {
                        VStack(spacing: 16) {
                            ProgressView()
                                .scaleEffect(1.5)
                            Text("Searching for long mixes...")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    } else if viewMode == .search && searchResults.isEmpty && !searchText.isEmpty {
                        emptySearchView
                    } else if viewMode == .myArtists && artistsManager.isLoadingMyArtists {
                        VStack(spacing: 16) {
                            ProgressView()
                                .scaleEffect(1.5)
                            Text("Loading mixes from your artists...")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    } else if viewMode == .myArtists && artistsManager.savedArtists.isEmpty {
                        emptyMyArtistsView
                    } else if viewMode == .myLikes && !authService.isAuthenticated {
                        myLikesConnectView
                    } else if viewMode == .myLikes && authService.isLoadingLikes {
                        VStack(spacing: 16) {
                            ProgressView()
                                .scaleEffect(1.5)
                            Text("Scanning your liked videos...")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    } else if viewMode == .myLikes && authService.likedMixes.isEmpty && authService.errorMessage == nil {
                        emptyMyLikesView
                    } else if viewMode == .myLikes, let error = authService.errorMessage {
                        myLikesErrorView(error)
                    } else if viewMode == .favorites && favorites.favorites.isEmpty {
                        emptyFavoritesView
                    } else if viewMode == .categories && service.isLoading && service.videos.isEmpty {
                        VStack(spacing: 16) {
                            ProgressView()
                                .scaleEffect(1.5)
                            Text("Loading YouTube mixes...")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    } else if let error = service.errorMessage, viewMode == .categories {
                        errorView(error)
                    } else {
                        VStack(spacing: 0) {
                            // Video count (only in categories mode)
                            if viewMode == .categories && !currentVideos.isEmpty {
                                Text("\(currentVideos.count) mixes (1hr+)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .padding(.top, 8)
                            }

                            // Save Artist button (only in search mode with results)
                            if viewMode == .search && !searchResults.isEmpty && !lastSearchQuery.isEmpty {
                                saveArtistBanner
                            }

                            // My Artists info header (shows which artists are included)
                            if viewMode == .myArtists && !artistsManager.savedArtists.isEmpty {
                                myArtistsHeader
                            }

                            // My Likes header
                            if viewMode == .myLikes && !authService.likedMixes.isEmpty {
                                myLikesHeader
                            }

                            // Video grid
                            if currentVideos.isEmpty && !service.isLoading {
                                VStack(spacing: 16) {
                                    Spacer()
                                    Image(systemName: "play.rectangle")
                                        .font(.system(size: 60))
                                        .foregroundColor(.gray)
                                    Text("No mixes found")
                                        .font(.title2)
                                        .foregroundColor(.gray)
                                    Text("Try a different category or search")
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                    Spacer()
                                }
                            } else {
                                videoGrid
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle(navigationTitle)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button(action: {
                            Task {
                                await service.fetchAllCategories(forceRefresh: true)
                            }
                        }) {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .task {
                if isInitialLoad {
                    isInitialLoad = false

                    // STEP 1: Load cached data immediately for instant display
                    if service.hasCachedData() {
                        await MainActor.run {
                            service.videos = service.getCachedVideos()
                        }
                        // Load cached thumbnails for displayed videos
                        await loadCachedThumbnails()

                        // If cache is still valid, just load missing thumbnails
                        if service.isCacheValid() {
                            await loadMissingThumbnails()
                            return
                        }
                    }

                    // STEP 2: Fetch fresh data (cache expired or empty)
                    await service.fetchAllCategories()
                    await loadMissingThumbnails()
                }
            }
            .sheet(isPresented: $showAuthView) {
                YouTubeAuthView()
            }
        }
    }

    private var navigationTitle: String {
        switch viewMode {
        case .categories:
            return "YouTube Mixes"
        case .search:
            return "Search Results"
        case .myArtists:
            return "My Artists"
        case .myLikes:
            return "My Likes"
        case .favorites:
            return "Favorites"
        }
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        HStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)

                TextField("Search artist or mix...", text: $searchText)
                    .textFieldStyle(PlainTextFieldStyle())
                    .autocorrectionDisabled()
                    .onSubmit {
                        performSearch()
                    }

                if !searchText.isEmpty {
                    Button(action: {
                        searchText = ""
                        searchResults = []
                        if viewMode == .search {
                            viewMode = .categories
                        }
                    }) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                }
            }
            .padding(10)
            .background(Color(.systemGray6))
            .cornerRadius(10)

            if !searchText.isEmpty {
                Button("Search") {
                    performSearch()
                }
                .fontWeight(.medium)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Mode Toggle

    private var modeToggle: some View {
        HStack(spacing: 0) {
            ForEach([
                ("Categories", ViewMode.categories, "square.grid.2x2"),
                ("My Artists", ViewMode.myArtists, "person.fill"),
                ("My Likes", ViewMode.myLikes, "hand.thumbsup.fill"),
                ("Favorites", ViewMode.favorites, "heart.fill")
            ], id: \.0) { title, mode, icon in
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        viewMode = mode
                        // Load My Artists videos when switching to that tab
                        if mode == .myArtists && artistsManager.myArtistsVideos.isEmpty && !artistsManager.savedArtists.isEmpty {
                            Task {
                                await artistsManager.fetchMyArtistsVideos()
                            }
                        }
                        // Load My Likes when switching to that tab
                        if mode == .myLikes && authService.isAuthenticated && authService.likedMixes.isEmpty {
                            Task {
                                await authService.fetchLikedMixes()
                            }
                        }
                    }
                }) {
                    VStack(spacing: 4) {
                        HStack(spacing: 2) {
                            Image(systemName: icon)
                                .font(.system(size: 10))
                            Text(title)
                                .font(.system(size: 10))
                                .fontWeight(viewMode == mode ? .semibold : .regular)
                            // Show count badges
                            if mode == .myArtists && !artistsManager.savedArtists.isEmpty {
                                Text("(\(artistsManager.savedArtists.count))")
                                    .font(.system(size: 8))
                                    .foregroundColor(.secondary)
                            } else if mode == .myLikes && !authService.likedMixes.isEmpty {
                                Text("(\(authService.likedMixes.count))")
                                    .font(.system(size: 8))
                                    .foregroundColor(.secondary)
                            } else if mode == .favorites && !favorites.favorites.isEmpty {
                                Text("(\(favorites.favorites.count))")
                                    .font(.system(size: 8))
                                    .foregroundColor(.secondary)
                            }
                        }
                        .foregroundColor(viewMode == mode ? .primary : .secondary)

                        Rectangle()
                            .fill(viewMode == mode ? Color.red : Color.clear)
                            .frame(height: 2)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 8)
    }

    // MARK: - Category Picker

    private var categoryPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(YouTubeMixCategory.allCases) { category in
                    CategoryButton(
                        category: category,
                        isSelected: selectedCategory == category,
                        videoCount: service.videos[category]?.count ?? 0
                    ) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                            selectedCategory = category
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    // MARK: - Video Grid

    private var videoGrid: some View {
        ScrollView {
            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 16),
                GridItem(.flexible(), spacing: 16)
            ], spacing: 16) {
                ForEach(currentVideos) { video in
                    YouTubeVideoThumbnailView(
                        video: video,
                        thumbnail: thumbnails[video.id],
                        isFavorite: favorites.isFavorite(video),
                        width: 180,
                        height: 100
                    ) {
                        openInYouTube(video)
                    }
                    .contextMenu {
                        Button(action: {
                            favorites.toggleFavorite(video)
                        }) {
                            Label(
                                favorites.isFavorite(video) ? "Remove from Favorites" : "Add to Favorites",
                                systemImage: favorites.isFavorite(video) ? "heart.slash" : "heart"
                            )
                        }

                        Button(action: {
                            openInYouTube(video)
                        }) {
                            Label("Open in YouTube", systemImage: "play.rectangle")
                        }
                    }
                    .onAppear {
                        loadThumbnail(for: video)
                    }
                }
            }
            .padding()
        }
    }

    // MARK: - Empty States

    private var emptySearchView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.system(size: 60))
                .foregroundColor(.gray)
            Text("No mixes found")
                .font(.title2)
                .foregroundColor(.gray)
            if let error = searchError {
                Text(error)
                    .font(.subheadline)
                    .foregroundColor(.red)
            } else {
                Text("Try a different artist or search term")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
    }

    private var emptyFavoritesView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "heart")
                .font(.system(size: 60))
                .foregroundColor(.gray)
            Text("No favorites yet")
                .font(.title2)
                .foregroundColor(.gray)
            Text("Long press on any video to add it to favorites")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Spacer()
        }
    }

    private var emptyMyArtistsView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "person.badge.plus")
                .font(.system(size: 60))
                .foregroundColor(.gray)
            Text("No saved artists")
                .font(.title2)
                .foregroundColor(.gray)
            Text("Search for an artist and tap \"Save Artist\" to add them to your feed")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            // Show list of saved artists with option to remove
            if !artistsManager.savedArtists.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your Artists:")
                        .font(.headline)
                        .padding(.top)

                    ForEach(artistsManager.savedArtists) { artist in
                        HStack {
                            Text(artist.name)
                            Spacer()
                            Button(action: {
                                artistsManager.removeArtist(artist)
                            }) {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.red)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
                .padding()
            }
            Spacer()
        }
    }

    private var saveArtistBanner: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Found \(searchResults.count) mixes for \"\(lastSearchQuery)\"")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button(action: {
                if artistsManager.isArtistSaved(lastSearchQuery) {
                    artistsManager.removeArtistByName(lastSearchQuery)
                } else {
                    artistsManager.saveArtist(lastSearchQuery)
                }
            }) {
                HStack(spacing: 4) {
                    Image(systemName: artistsManager.isArtistSaved(lastSearchQuery) ? "checkmark.circle.fill" : "plus.circle")
                        .font(.caption)
                    Text(artistsManager.isArtistSaved(lastSearchQuery) ? "Saved" : "Save Artist")
                        .font(.caption)
                        .fontWeight(.medium)
                }
                .foregroundColor(artistsManager.isArtistSaved(lastSearchQuery) ? .green : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 16)
                        .fill(artistsManager.isArtistSaved(lastSearchQuery) ? Color.green.opacity(0.2) : Color.red)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(.systemGray6))
    }

    private var myArtistsHeader: some View {
        VStack(spacing: 8) {
            HStack {
                Text("\(artistsManager.myArtistsVideos.count) mixes from \(artistsManager.savedArtists.count) artists")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                Button(action: {
                    Task {
                        await artistsManager.fetchMyArtistsVideos()
                    }
                }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            // Scrollable list of saved artists as chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(artistsManager.savedArtists) { artist in
                        HStack(spacing: 4) {
                            Text(artist.name)
                                .font(.caption2)
                            Button(action: {
                                artistsManager.removeArtist(artist)
                                // Refresh the list
                                Task {
                                    await artistsManager.fetchMyArtistsVideos()
                                }
                            }) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .bold))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.red.opacity(0.2))
                        .foregroundColor(.red)
                        .cornerRadius(12)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - My Likes Views

    private var myLikesConnectView: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: "hand.thumbsup.circle")
                .font(.system(size: 80))
                .foregroundColor(.red.opacity(0.8))

            Text("Connect YouTube")
                .font(.title2)
                .fontWeight(.semibold)

            Text("Sign in to scan your liked videos for long mixes (1hr+)")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button(action: {
                showAuthView = true
            }) {
                HStack {
                    Image(systemName: "link")
                    Text("Connect Account")
                }
                .font(.headline)
                .foregroundColor(.white)
                .padding(.horizontal, 32)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                gradient: Gradient(colors: [
                                    Color.red,
                                    Color.red.opacity(0.8)
                                ]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .shadow(color: Color.red.opacity(0.4), radius: 12, x: 0, y: 4)
            }

            Spacer()
        }
    }

    private var emptyMyLikesView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "hand.thumbsup")
                .font(.system(size: 60))
                .foregroundColor(.gray)
            Text("No mixes found in your likes")
                .font(.title2)
                .foregroundColor(.gray)
            Text("Like some DJ sets, live performances, or music mixes on YouTube (1hr+)")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button(action: {
                Task {
                    await authService.fetchLikedMixes(forceRefresh: true)
                }
            }) {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)

            Spacer()
        }
    }

    private func myLikesErrorView(_ error: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 60))
                .foregroundColor(.orange)
            Text("Error Loading Likes")
                .font(.title2)
            Text(error)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            if error.contains("expired") || error.contains("reconnect") {
                Button(action: {
                    authService.logout()
                    showAuthView = true
                }) {
                    HStack {
                        Image(systemName: "link")
                        Text("Reconnect Account")
                    }
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.red)
                    )
                }
            } else {
                Button("Try Again") {
                    Task {
                        await authService.fetchLikedMixes(forceRefresh: true)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var myLikesHeader: some View {
        HStack {
            Text("\(authService.likedMixes.count) mixes found in your likes")
                .font(.caption)
                .foregroundColor(.secondary)

            Spacer()

            Menu {
                Button(action: {
                    Task {
                        await authService.fetchLikedMixes(forceRefresh: true)
                    }
                }) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }

                Divider()

                Button(role: .destructive, action: {
                    authService.logout()
                }) {
                    Label("Disconnect YouTube", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func errorView(_ error: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 60))
                .foregroundColor(.red)
            Text("Error Loading Mixes")
                .font(.title2)
            Text(error)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button("Try Again") {
                Task {
                    await service.fetchAllCategories(forceRefresh: true)
                }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Helpers

    private func performSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }

        viewMode = .search
        isSearching = true
        searchError = nil
        lastSearchQuery = query // Track for "Save Artist" button

        Task {
            do {
                let results = try await service.searchCustomQuery(query)
                await MainActor.run {
                    searchResults = results
                    isSearching = false
                }
            } catch {
                await MainActor.run {
                    searchError = error.localizedDescription
                    searchResults = []
                    isSearching = false
                }
            }
        }
    }

    private func loadThumbnail(for video: YouTubeVideo) {
        guard thumbnails[video.id] == nil else { return }

        Task {
            // Use the thumbnail cache (checks disk first, fetches if needed)
            if let image = await YouTubeThumbnailCache.shared.getOrFetchThumbnail(
                for: video.id,
                thumbnailURL: video.thumbnailURL
            ) {
                await MainActor.run {
                    thumbnails[video.id] = image
                }
            }
        }
    }

    /// Load thumbnails from disk cache for instant display
    private func loadCachedThumbnails() async {
        let allVideos = service.videos.values.flatMap { $0 }
        for video in allVideos {
            if let cached = await YouTubeThumbnailCache.shared.getThumbnail(for: video.id) {
                await MainActor.run {
                    thumbnails[video.id] = cached
                }
            }
        }
    }

    /// Load any missing thumbnails from network
    private func loadMissingThumbnails() async {
        let allVideos = service.videos.values.flatMap { $0 }
        for video in allVideos {
            if thumbnails[video.id] == nil {
                if let image = await YouTubeThumbnailCache.shared.getOrFetchThumbnail(
                    for: video.id,
                    thumbnailURL: video.thumbnailURL
                ) {
                    await MainActor.run {
                        thumbnails[video.id] = image
                    }
                }
            }
        }
    }

    private func openInYouTube(_ video: YouTubeVideo) {
        // Try YouTube app first, then fall back to web
        if let appURL = video.youtubeAppURL,
           UIApplication.shared.canOpenURL(appURL) {
            UIApplication.shared.open(appURL)
        } else if let webURL = video.youtubeWebURL {
            UIApplication.shared.open(webURL)
        }
    }
}

// MARK: - Category Button

struct CategoryButton: View {
    let category: YouTubeMixCategory
    let isSelected: Bool
    let videoCount: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: category.icon)
                    .font(.caption)
                Text(category.rawValue)
                    .font(.subheadline)
                    .fontWeight(isSelected ? .semibold : .regular)
                if videoCount > 0 {
                    Text("(\(videoCount))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isSelected ? Color(hex: category.color) : Color.gray.opacity(0.2))
            )
            .foregroundColor(isSelected ? .white : .primary)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Video Thumbnail View

struct YouTubeVideoThumbnailView: View {
    let video: YouTubeVideo
    let thumbnail: UIImage?
    let isFavorite: Bool
    let width: CGFloat
    let height: CGFloat
    let onTap: () -> Void

    init(video: YouTubeVideo, thumbnail: UIImage?, isFavorite: Bool = false, width: CGFloat, height: CGFloat, onTap: @escaping () -> Void) {
        self.video = video
        self.thumbnail = thumbnail
        self.isFavorite = isFavorite
        self.width = width
        self.height = height
        self.onTap = onTap
    }

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 8) {
                ZStack {
                    // Thumbnail or placeholder
                    if let thumbnail = thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: width, height: height)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(colors: [
                                        Color.red.opacity(0.4),
                                        Color.red.opacity(0.2)
                                    ]),
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: width, height: height)
                            .overlay {
                                Image(systemName: "play.rectangle.fill")
                                    .font(.largeTitle)
                                    .foregroundColor(.white.opacity(0.6))
                            }
                    }

                    // YouTube icon overlay - indicates opens in YouTube
                    Circle()
                        .fill(Color.red)
                        .frame(width: 40, height: 40)
                        .overlay {
                            Image(systemName: "play.rectangle.fill")
                                .foregroundColor(.white)
                                .font(.caption)
                        }

                    // Favorite indicator
                    if isFavorite {
                        VStack {
                            HStack {
                                Image(systemName: "heart.fill")
                                    .foregroundColor(.red)
                                    .font(.caption)
                                    .padding(4)
                                    .background(Color.white.opacity(0.9))
                                    .clipShape(Circle())
                                    .padding(6)
                                Spacer()
                            }
                            Spacer()
                        }
                    }

                    // Duration badge
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(video.formattedDuration)
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.7))
                                .cornerRadius(4)
                                .padding(6)
                        }
                    }
                }
                .frame(width: width, height: height)

                // Video title
                Text(video.title)
                    .font(.caption)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: width, height: 32, alignment: .top)

                // Channel name
                Text(video.channelTitle)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(PlainButtonStyle())
    }
}
