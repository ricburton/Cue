    //
//  SoundCloudTabView.swift
//  Cue
//
//  Main SoundCloud tab interface with Liked, Playlists, and Popular tabs
//

import SwiftUI

/// Tab categories for SoundCloud content
enum SoundCloudTab: String, CaseIterable {
    case liked = "Liked"
    case playlists = "Playlists"
    case popular = "Popular"

    var icon: String {
        switch self {
        case .liked: return "heart.fill"
        case .playlists: return "list.bullet"
        case .popular: return "flame.fill"
        }
    }
}
struct SoundCloudTabView: View {
    @ObservedObject private var service = SoundCloudService.shared
    @State private var selectedTab: SoundCloudTab = .liked

    // Separate track lists for each tab
    @State private var likedTracks: [SoundCloudTrack] = []
    @State private var playlistTracks: [SoundCloudTrack] = []
    @State private var popularTracks: [SoundCloudTrack] = []

    // Loading states per tab
    @State private var isLoadingLiked = false
    @State private var isLoadingPlaylists = false
    @State private var isLoadingPopular = false

    @State private var showAuthView = false
    @State private var selectedTrack: SoundCloudTrack?
    @State private var trackArtwork: [Int: UIImage] = [:]
    @State private var errorMessage: String?

    // Separate tasks for each tab to avoid race conditions
    @State private var likedLoadTask: Task<Void, Never>?
    @State private var playlistsLoadTask: Task<Void, Never>?
    @State private var popularLoadTask: Task<Void, Never>?

    // Track which tabs have been loaded
    @State private var loadedTabs: Set<SoundCloudTab> = []

    @Binding var shouldRestorePlayback: Bool
    @Binding var restoredState: PlaybackState?

    init(shouldRestorePlayback: Binding<Bool> = .constant(false), restoredState: Binding<PlaybackState?> = .constant(nil)) {
        self._shouldRestorePlayback = shouldRestorePlayback
        self._restoredState = restoredState
    }

    /// Get tracks for the current tab
    private var currentTracks: [SoundCloudTrack] {
        switch selectedTab {
        case .liked: return likedTracks
        case .playlists: return playlistTracks
        case .popular: return popularTracks
        }
    }

    /// Check if current tab is loading
    private var isCurrentTabLoading: Bool {
        switch selectedTab {
        case .liked: return isLoadingLiked
        case .playlists: return isLoadingPlaylists
        case .popular: return isLoadingPopular
        }
    }

    /// Get all tracks across all tabs (for playback)
    private var allTracks: [SoundCloudTrack] {
        var trackDict: [Int: SoundCloudTrack] = [:]
        for track in likedTracks { trackDict[track.id] = track }
        for track in playlistTracks { trackDict[track.id] = track }
        for track in popularTracks { trackDict[track.id] = track }
        return Array(trackDict.values)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                mainContent
                    .zIndex(0)
                if let track = selectedTrack {
                    SoundCloudPlayerView(
                        track: track,
                        allTracks: allTracks,
                        onDismiss: {
                            withAnimation(.easeInOut(duration: 0.4)) {
                                selectedTrack = nil
                            }
                            PlaybackStateManager.shared.clearState()
                            print("🗑️ Cleared SoundCloud playback state on user dismiss")
                        },
                        onTrackChange: { newTrack in
                            selectedTrack = newTrack
                        }
                    )
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.95, anchor: .center).combined(with: .opacity),
                            removal: .opacity.combined(with: .scale(scale: 1.1, anchor: .center))
                        )
                    )
                    .zIndex(1)
                }
            }
            .animation(.easeInOut(duration: 0.4), value: selectedTrack)
            .navigationTitle("SoundCloud")
            .toolbar { toolbarContent }
            .sheet(isPresented: $showAuthView, onDismiss: handleAuthDismiss) {
                SoundCloudAuthView()
            }
            .task(id: service.isAuthenticated) {
                await handleAuthStateChange()
            }
            .onAppear {
                // Ensure data loads on appear if authenticated and no tracks yet
                if service.isAuthenticated && likedTracks.isEmpty && !isLoadingLiked {
                    print("📋 SoundCloud: onAppear - loading tabs (authenticated but empty)")
                    loadAllTabs(forceRefresh: false)
                }
            }
            .onChange(of: selectedTab) { _, newTab in
                // Load the tab if it hasn't been loaded yet
                if !loadedTabs.contains(newTab) {
                    loadTracksForTab(newTab, forceRefresh: false)
                }
            }
            .onChange(of: allTracks) { _, _ in
                if shouldRestorePlayback, let state = restoredState, state.source == .soundcloud {
                    restoreSoundCloudPlayback(state: state)
                }
            }
        }
    }

    // MARK: - Main Content

    @ViewBuilder
    private var mainContent: some View {
        ZStack {
            if isCurrentTabLoading && currentTracks.isEmpty {
                ProgressView()
                    .scaleEffect(1.5)
            } else if !service.isAuthenticated {
                notConnectedView
            } else if let error = errorMessage {
                errorView(error)
            } else if currentTracks.isEmpty {
                emptyTabView
            } else {
                tracksContentView
            }
        }
    }

    private var notConnectedView: some View {
        VStack(spacing: 24) {
            Image(systemName: "waveform.circle")
                .font(.system(size: 80))
                .foregroundColor(.orange.opacity(0.8))

            Text("Connect to SoundCloud")
                .font(.title2)
                .fontWeight(.semibold)

            Text("Access your liked tracks and long mixes over 1 hour")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Button(action: { showAuthView = true }) {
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
                                    Color(hex: "ff5500"),
                                    Color(hex: "ff3300")
                                ]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .shadow(color: Color(hex: "ff5500").opacity(0.5), radius: 12, x: 0, y: 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func errorView(_ errorMessage: String) -> some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 60))
                .foregroundColor(.orange)
            Text("Error Loading Tracks")
                .font(.title2)
                .foregroundColor(.primary)
            Text(errorMessage)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            errorButton(for: errorMessage)
        }
    }

    @ViewBuilder
    private func errorButton(for errorMessage: String) -> some View {
        if errorMessage.contains("authenticated") || errorMessage.contains("Unauthorized") || errorMessage.contains("expired") {
            Button(action: {
                self.errorMessage = nil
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
                        .fill(Color.orange)
                )
            }
        } else if errorMessage.contains("Network") || errorMessage.contains("connection") || errorMessage.contains("timeout") {
            Button("Retry") {
                self.errorMessage = nil
                loadTracksForTab(selectedTab, forceRefresh: true)
            }
            .font(.headline)
            .foregroundColor(.white)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.blue)
            )
        } else {
            Button("Try Again") {
                self.errorMessage = nil
                loadTracksForTab(selectedTab, forceRefresh: true)
            }
            .padding()
        }
    }

    private var emptyTabView: some View {
        VStack(spacing: 0) {
            tabPicker
                .padding(.top, 8)

            Spacer()

            VStack(spacing: 20) {
                Image(systemName: emptyStateIcon)
                    .font(.system(size: 60))
                    .foregroundColor(.gray)
                Text(emptyStateTitle)
                    .font(.title2)
                    .foregroundColor(.gray)
                Text(emptyStateMessage)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                Text("Note: Some tracks may be geo-blocked or behind paywalls")
                    .font(.caption)
                    .foregroundColor(.secondary.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            Spacer()
        }
    }

    private var tracksContentView: some View {
        VStack(spacing: 0) {
            // Fixed header that stays visible
            VStack(spacing: 8) {
                tabPicker
                    .padding(.top, 8)

                Text("🎵 \(currentTracks.count) streamable mixes (1hr+)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            .background(Color(.systemBackground))

            trackListView
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if service.isAuthenticated {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button(action: {
                        clearCurrentTabTracks()
                        loadTracksForTab(selectedTab, forceRefresh: true)
                    }) {
                        Label("Refresh \(selectedTab.rawValue)", systemImage: "arrow.clockwise")
                    }
                    Button(action: {
                        clearAllTracks()
                        loadAllTabs(forceRefresh: true)
                    }) {
                        Label("Refresh All", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Divider()
                    Button(role: .destructive, action: {
                        service.logout()
                        clearAllTracks()
                        errorMessage = nil
                    }) {
                        Label("Disconnect", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    // MARK: - Event Handlers

    private func handleAuthDismiss() {
        if service.isAuthenticated && likedTracks.isEmpty {
            print("📋 SoundCloud: Auth sheet dismissed, loading tracks...")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                loadAllTabs(forceRefresh: false)
            }
        }
    }

    private func handleAuthStateChange() async {
        print("📋 Task triggered for auth state: \(service.isAuthenticated)")

        if service.isAuthenticated && likedTracks.isEmpty {
            print("📋 Will load tracks (authenticated and empty)")
            try? await Task.sleep(nanoseconds: 100_000_000)

            if !Task.isCancelled {
                loadAllTabs(forceRefresh: false)
            }
        }
    }

    private func restoreSoundCloudPlayback(state: PlaybackState) {
        // Find the track with the matching ID across all tabs
        guard let trackId = Int(state.identifier),
              let track = allTracks.first(where: { $0.id == trackId }) else {
            print("⚠️ Could not find SoundCloud track with ID: \(state.identifier)")
            shouldRestorePlayback = false
            return
        }

        print("✅ Restoring SoundCloud playback: \(track.title) at \(state.position)s")

        // Open the track to start playback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.selectedTrack = track
            self.shouldRestorePlayback = false

            // The SoundCloudPlayerView will seek to the position and auto-play
        }
    }

    // MARK: - Tab Picker

    private var tabPicker: some View {
        HStack(spacing: 0) {
            ForEach(SoundCloudTab.allCases, id: \.self) { tab in
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedTab = tab
                    }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 12, weight: .medium))
                        Text(tab.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundColor(selectedTab == tab ? .white : .secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selectedTab == tab ? Color.orange : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.systemGray6))
        )
        .padding(.horizontal)
    }

    // MARK: - Empty State

    private var emptyStateIcon: String {
        switch selectedTab {
        case .liked: return "heart.slash"
        case .playlists: return "list.bullet"
        case .popular: return "flame"
        }
    }

    private var emptyStateTitle: String {
        switch selectedTab {
        case .liked: return "No liked mixes found"
        case .playlists: return "No playlist mixes found"
        case .popular: return "No popular mixes found"
        }
    }

    private var emptyStateMessage: String {
        switch selectedTab {
        case .liked: return "Like some tracks over 1 hour on SoundCloud that are available for streaming"
        case .playlists: return "Add some long mixes to your playlists on SoundCloud"
        case .popular: return "Popular mixes couldn't be loaded right now"
        }
    }

    // MARK: - Track List

    private var trackListView: some View {
        ScrollView {
            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 16),
                GridItem(.flexible(), spacing: 16)
            ], spacing: 16) {
                ForEach(currentTracks) { track in
                    TrackThumbnailView(
                        track: track,
                        artwork: trackArtwork[track.id],
                        width: 180,
                        height: 120
                    ) {
                        selectedTrack = track
                    }
                }
            }
            .padding()
        }
    }
    
    // MARK: - Loading Functions

    /// Clear tracks for the current tab
    private func clearCurrentTabTracks() {
        switch selectedTab {
        case .liked: likedTracks = []
        case .playlists: playlistTracks = []
        case .popular: popularTracks = []
        }
        loadedTabs.remove(selectedTab)
    }

    /// Clear all tracks
    private func clearAllTracks() {
        likedTracks = []
        playlistTracks = []
        popularTracks = []
        loadedTabs.removeAll()
    }

    /// Load all tabs in parallel
    private func loadAllTabs(forceRefresh: Bool) {
        print("🔄 SoundCloud: Loading all tabs in parallel...")
        loadLikedTab(forceRefresh: forceRefresh)
        loadPlaylistsTab(forceRefresh: forceRefresh)
        loadPopularTab(forceRefresh: forceRefresh)
    }

    /// Load tracks for a specific tab - dispatches to the correct loader
    private func loadTracksForTab(_ tab: SoundCloudTab, forceRefresh: Bool) {
        switch tab {
        case .liked:
            loadLikedTab(forceRefresh: forceRefresh)
        case .playlists:
            loadPlaylistsTab(forceRefresh: forceRefresh)
        case .popular:
            loadPopularTab(forceRefresh: forceRefresh)
        }
    }

    /// Load Liked tab - includes liked tracks + liked tracks from playlists
    private func loadLikedTab(forceRefresh: Bool) {
        print("❤️ SoundCloud: Loading Liked tab...")

        likedLoadTask?.cancel()

        likedLoadTask = Task {
            await MainActor.run { isLoadingLiked = true }

            do {
                // Fetch both liked tracks and playlist tracks
                async let likedResult = service.fetchLikes()
                async let playlistResult = service.fetchPlaylistTracks()

                let fetchedLiked = try await likedResult
                let fetchedPlaylist = try await playlistResult

                print("✅ SoundCloud: fetchLikes() returned \(fetchedLiked.count) tracks")
                print("✅ SoundCloud: fetchPlaylistTracks() returned \(fetchedPlaylist.count) tracks")

                // Get IDs of liked tracks
                let likedIds = Set(fetchedLiked.map { $0.id })

                // Find playlist tracks that are also liked (they should appear in Liked)
                let playlistLikedTracks = fetchedPlaylist.filter { likedIds.contains($0.id) }
                print("✅ SoundCloud: \(playlistLikedTracks.count) playlist tracks are also liked")

                // Merge: all liked + any playlist tracks that are liked (dedupe by ID)
                var mergedDict: [Int: SoundCloudTrack] = [:]
                for track in fetchedLiked {
                    mergedDict[track.id] = track
                }
                for track in playlistLikedTracks {
                    mergedDict[track.id] = track
                }

                let mergedTracks = Array(mergedDict.values)
                let sortedTracks = sortTracks(mergedTracks)

                // Store playlist tracks that are NOT liked for Playlists tab
                let nonLikedPlaylistTracks = fetchedPlaylist.filter { !likedIds.contains($0.id) }

                await MainActor.run {
                    self.likedTracks = sortedTracks
                    self.playlistTracks = sortTracks(nonLikedPlaylistTracks)
                    self.loadedTabs.insert(.liked)
                    self.loadedTabs.insert(.playlists)
                    self.isLoadingLiked = false
                    self.isLoadingPlaylists = false
                    print("✅ SoundCloud: Liked tab updated with \(sortedTracks.count) tracks")
                    print("✅ SoundCloud: Playlists tab updated with \(nonLikedPlaylistTracks.count) non-liked tracks")
                }

                await loadMissingArtwork(for: sortedTracks)
                await loadMissingArtwork(for: nonLikedPlaylistTracks)

            } catch {
                if Task.isCancelled { return }
                print("❌ SoundCloud: Liked tab failed: \(error)")
                await MainActor.run {
                    self.isLoadingLiked = false
                    if selectedTab == .liked {
                        self.errorMessage = (error as? SoundCloudError)?.localizedDescription ?? "Could not load liked tracks"
                    }
                }
            }
        }
    }

    /// Load Playlists tab - shows only non-liked saved tracks
    /// Note: This is loaded together with Liked tab for efficiency
    private func loadPlaylistsTab(forceRefresh: Bool) {
        print("📋 SoundCloud: Loading Playlists tab...")

        // If Liked tab was already loaded, Playlists data is already available
        if loadedTabs.contains(.playlists) && !forceRefresh {
            print("📋 SoundCloud: Playlists already loaded from Liked tab fetch")
            return
        }

        // If not, trigger a full reload via Liked tab (which loads both)
        if !loadedTabs.contains(.liked) {
            loadLikedTab(forceRefresh: forceRefresh)
            return
        }

        // Force refresh - reload both
        playlistsLoadTask?.cancel()

        playlistsLoadTask = Task {
            await MainActor.run { isLoadingPlaylists = true }

            do {
                let fetchedTracks = try await service.fetchPlaylistTracks()
                print("✅ SoundCloud: fetchPlaylistTracks() returned \(fetchedTracks.count) tracks")

                // Filter out tracks that are in the Liked list
                let likedIds = Set(likedTracks.map { $0.id })
                let nonLikedTracks = fetchedTracks.filter { !likedIds.contains($0.id) }

                let sortedTracks = sortTracks(nonLikedTracks)

                await MainActor.run {
                    self.playlistTracks = sortedTracks
                    self.loadedTabs.insert(.playlists)
                    self.isLoadingPlaylists = false
                    print("✅ SoundCloud: Playlists tab updated with \(sortedTracks.count) non-liked tracks")
                }

                await loadMissingArtwork(for: sortedTracks)

            } catch {
                if Task.isCancelled { return }
                print("❌ SoundCloud: Playlists tab failed: \(error)")
                await MainActor.run {
                    self.isLoadingPlaylists = false
                    if selectedTab == .playlists {
                        self.errorMessage = (error as? SoundCloudError)?.localizedDescription ?? "Could not load playlist tracks"
                    }
                }
            }
        }
    }

    /// Load Popular tab
    private func loadPopularTab(forceRefresh: Bool) {
        print("🔥 SoundCloud: Loading Popular tab...")

        popularLoadTask?.cancel()

        popularLoadTask = Task {
            await MainActor.run { isLoadingPopular = true }

            do {
                let fetchedTracks = try await service.fetchPopularThisWeek()
                print("✅ SoundCloud: fetchPopularThisWeek() returned \(fetchedTracks.count) tracks")

                let sortedTracks = sortTracks(fetchedTracks)

                await MainActor.run {
                    self.popularTracks = sortedTracks
                    self.loadedTabs.insert(.popular)
                    self.isLoadingPopular = false
                    print("✅ SoundCloud: Popular tab updated with \(sortedTracks.count) tracks")
                }

                await loadMissingArtwork(for: sortedTracks)

            } catch {
                if Task.isCancelled { return }
                print("❌ SoundCloud: Popular tab failed: \(error)")
                await MainActor.run {
                    self.isLoadingPopular = false
                    if selectedTab == .popular {
                        self.errorMessage = (error as? SoundCloudError)?.localizedDescription ?? "Could not load popular tracks"
                    }
                }
            }
        }
    }

    /// Sort tracks by popularity (playback count), then by duration
    private func sortTracks(_ tracks: [SoundCloudTrack]) -> [SoundCloudTrack] {
        return tracks.sorted { track1, track2 in
            let count1 = track1.playbackCount ?? 0
            let count2 = track2.playbackCount ?? 0

            if count1 == count2 {
                return track1.durationInSeconds > track2.durationInSeconds
            }
            return count1 > count2
        }
    }

    /// Load artwork from disk cache (instant)
    private func loadCachedArtwork(for tracks: [SoundCloudTrack]) async {
        for track in tracks {
            if Task.isCancelled { break }
            if let cached = await SoundCloudArtworkCache.shared.getArtwork(for: track.id) {
                await MainActor.run {
                    trackArtwork[track.id] = cached
                }
            }
        }
    }

    /// Load artwork that isn't cached yet (from network, then cache)
    private func loadMissingArtwork(for tracks: [SoundCloudTrack]) async {
        for track in tracks {
            if Task.isCancelled { break }

            // Skip if already in memory
            if trackArtwork[track.id] != nil { continue }

            // Check disk cache first
            if let cached = await SoundCloudArtworkCache.shared.getArtwork(for: track.id) {
                await MainActor.run {
                    trackArtwork[track.id] = cached
                }
                continue
            }

            // Fetch from network
            if let artwork = await service.fetchArtwork(for: track) {
                // Save to disk cache
                await SoundCloudArtworkCache.shared.saveArtwork(artwork, for: track.id)
                await MainActor.run {
                    trackArtwork[track.id] = artwork
                }
            }
        }
    }
}

struct TrackThumbnailView: View {
    let track: SoundCloudTrack
    let artwork: UIImage?
    let width: CGFloat
    let height: CGFloat
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 8) {
                ZStack {
                    // Artwork or placeholder
                    if let artwork = artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: width, height: height)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(colors: [
                                        Color.orange.opacity(0.4),
                                        Color.orange.opacity(0.2)
                                    ]),
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: width, height: height)
                            .overlay {
                                Image(systemName: "waveform")
                                    .font(.largeTitle)
                                    .foregroundColor(.white.opacity(0.6))
                            }
                    }

                }
                .frame(width: width, height: height)

                // Track title - always 2 lines of space
                Text(track.title)
                    .font(.caption)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: width, height: 32, alignment: .top)
            }
        }
        .buttonStyle(PlainButtonStyle())
    }
    
    private func formatDuration(_ duration: TimeInterval) -> String {
        let roundedMinutes = Int(round(duration / 60.0))
        let hours = roundedMinutes / 60
        let minutes = roundedMinutes % 60
        
        if hours > 0 {
            return String(format: "%dh %dm", hours, minutes)
        } else {
            return String(format: "%dm", minutes)
        }
    }
}

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue:  Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}
