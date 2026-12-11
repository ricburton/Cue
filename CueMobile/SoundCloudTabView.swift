import SwiftUI

private enum SoundCloudTab: String, CaseIterable, Identifiable {
    case collection = "Collection"
    case liked = "Likes"
    case playlists = "Playlists"
    case discover = "Discover"
    var id: Self { self }
}

private enum SoundCloudAvailability: String, CaseIterable {
    case all = "All tracks"
    case backedUp = "Backed up"
    case downloaded = "Downloaded"
}

private enum SoundCloudLength: String, CaseIterable {
    case all = "All"
    case ten = "10m+"
    case thirty = "30m+"
    case hour = "1h+"
    case twoHours = "2h+"

    var seconds: Double {
        switch self {
        case .all: return 0
        case .ten: return 600
        case .thirty: return 1800
        case .hour: return 3600
        case .twoHours: return 7200
        }
    }
}

struct SoundCloudTabView: View {
    @ObservedObject private var library = LibraryDownloads.shared
    @State private var length = SoundCloudLength.all
    @State private var reconnectNeeded = false
    @State private var availability = SoundCloudAvailability.all
    @State private var copiesByURL: [URL: [Mix]] = [:]
    @ObservedObject private var service = SoundCloudService.shared
    @State private var selectedTab = SoundCloudTab.collection
    @State private var lists: [SoundCloudTab: [SoundCloudTrack]] = [.collection: SoundCloudCollection.bundled]
    @State private var query = ""
    @State private var showAuth = false
    @State private var error: String?
    @State private var loading = false
    @State private var reload = 0
    @State private var selectedTrack: SoundCloudTrack?
    @State private var queue: [SoundCloudTrack] = []
    @State private var pendingLibraryCopy: Mix?
    @Binding var shouldRestorePlayback: Bool
    @Binding var restoredState: PlaybackState?

    init(shouldRestorePlayback: Binding<Bool> = .constant(false), restoredState: Binding<PlaybackState?> = .constant(nil)) {
        _shouldRestorePlayback = shouldRestorePlayback
        _restoredState = restoredState
    }

    private var showingWebsite: Bool {
        selectedTab == .collection || lists[selectedTab]?.isEmpty != false
    }

    private var tracks: [SoundCloudTrack] {
        let source = lists[showingWebsite ? .collection : selectedTab] ?? []
        return source.filter { track in
            guard track.durationInSeconds >= length.seconds else { return false }
            let matchesSearch = query.isEmpty || track.title.localizedCaseInsensitiveContains(query)
                || track.user?.username.localizedCaseInsensitiveContains(query) == true
            guard matchesSearch else { return false }
            switch availability {
            case .all: return true
            case .backedUp: return libraryCopy(for: track) != nil
            case .downloaded: return libraryCopy(for: track).map { library.saved.contains($0.id) } ?? false
            }
        }
    }

    private func libraryCopy(for track: SoundCloudTrack) -> Mix? {
        guard let url = track.webURL, let copies = copiesByURL[url] else { return nil }
        return copies.first { library.saved.contains($0.id) }
            ?? copies.first { library.pending.contains($0.id) } ?? copies.first
    }

    private func playLibraryCopy(_ copy: Mix) {
        let playerQueue = tracks.compactMap(libraryCopy(for:))
        LibraryPlayer.shared.open(copy, in: playerQueue.contains(where: { $0.id == copy.id }) ? playerQueue : [copy])
        NotificationCenter.default.post(name: .cueShowLibraryPlayer, object: nil)
    }


    var body: some View {
        NavigationStack {
            collectionContent
            .navigationTitle("SoundCloud")
            .searchable(text: $query, prompt: "Track or artist")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    availabilityMenu
                    accountMenu
                }
            }
            .sheet(isPresented: $showAuth, onDismiss: {
                if service.isAuthenticated, selectedTab != .collection { reload += 1 }
            }) { SoundCloudAuthView() }
            .fullScreenCover(item: $selectedTrack, onDismiss: {
                if let copy = pendingLibraryCopy {
                    pendingLibraryCopy = nil
                    playLibraryCopy(copy)
                }
            }) { track in
                SoundCloudPlayerView(track: track, allTracks: queue, onDismiss: {
                    selectedTrack = nil
                    PlaybackStateManager.shared.clearState()
                }, onTrackChange: { selectedTrack = $0 }, onLibraryCopy: { copy in
                    pendingLibraryCopy = copy
                    selectedTrack = nil
                })
                .id(track.id)
            }
            .onReceive(library.$items) { items in
                copiesByURL = items.reduce(into: [:]) { result, mix in
                    if let url = mix.sourceURL { result[url, default: []].append(mix) }
                }
            }
            .task {
                if !library.items.contains(where: { $0.sourceURL?.host == "soundcloud.com" }) { await library.refresh() }
            }
            .onChange(of: service.isAuthenticated) { _, authenticated in
                if !authenticated { selectedTab = .collection }
            }
            .task(id: selectedTab.rawValue + "-" + String(reload)) { await loadTracks() }
            .onChange(of: shouldRestorePlayback) { _, _ in restoreIfNeeded() }
        }
    }

    private func loadTracks() async {
        let tab = selectedTab
        error = nil
        reconnectNeeded = false
        loading = true
        do {
            let result: [SoundCloudTrack]
            switch tab {
            case .collection:
                if let archive = lists[.collection], !archive.isEmpty {
                    result = archive
                } else {
                    result = try await SoundCloudCollection.fromWebsite()
                }
            case .liked: result = try await service.fetchLikes()
            case .playlists: result = try await service.fetchPlaylistTracks()
            case .discover: result = try await service.fetchPopularThisWeek()
            }
            try Task.checkCancellation()
            guard selectedTab == tab, tab == .collection || service.isAuthenticated else { return }
            lists[tab] = result
            restoreIfNeeded()
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
            if let failure = error as? SoundCloudError {
                switch failure {
                case .authFailed, .http(401): reconnectNeeded = true
                default: break
                }
            }
        }
        loading = false
    }

    private var availabilityMenu: some View {
        Menu {
            Picker("Availability", selection: $availability) {
                ForEach(SoundCloudAvailability.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        } label: {
            Image(systemName: availability == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("Filter by availability")
        .accessibilityValue(availability.rawValue)
    }

    private var accountMenu: some View {
        Menu {
            if selectedTab != .collection {
                Button("Refresh tracks", systemImage: "arrow.clockwise") { reload += 1 }
            }
            Button(service.isAuthenticated ? "Reconnect SoundCloud" : "Connect SoundCloud", systemImage: "person.crop.circle") {
                showAuth = true
            }
            if service.isAuthenticated {
                Button("Disconnect", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    service.logout()
                    lists = lists.filter { $0.key == .collection }
                    selectedTab = .collection
                }
            }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel("SoundCloud account")
    }

    private var collectionContent: some View {
        let visibleTracks = tracks
        return VStack(spacing: 0) {
            if service.isAuthenticated {
                Picker("SoundCloud library", selection: $selectedTab) {
                    ForEach(SoundCloudTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            Picker("Mix length", selection: $length) {
                ForEach(SoundCloudLength.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 6)
            accountStatus
            if loading && visibleTracks.isEmpty && lists[.collection]?.isEmpty != false {
                Spacer()
                ProgressView()
                Spacer()
            } else if let error, visibleTracks.isEmpty, lists[.collection]?.isEmpty != false {
                ContentUnavailableView {
                    Label("Couldn’t load tracks", systemImage: "waveform.badge.exclamationmark")
                } description: { Text(error) } actions: {
                    Button("Retry") { reload += 1 }
                }
            } else if visibleTracks.isEmpty {
                if availability != .all && query.isEmpty {
                    ContentUnavailableView {
                        Label(availability == .downloaded ? "No downloaded tracks" : "No backed-up tracks", systemImage: "arrow.down.circle")
                    } description: {
                        Text(availability == .downloaded ? "Download a backed-up track to listen offline." : "SoundCloud tracks appear here when their source link matches a recording in Music.")
                    } actions: { Button("Show all tracks") { availability = .all; length = .all } }
                } else if query.isEmpty {
                    ContentUnavailableView {
                        Label("No matching mixes", systemImage: "waveform")
                    } actions: { Button("Clear filters") { length = .all; availability = .all } }
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                List {
                    Section {
                        ForEach(visibleTracks) { track in
                            trackRow(track, queue: visibleTracks)
                        }
                    } header: {
                        Text(showingWebsite ? "Website collection · " + String(visibleTracks.count) + " tracks"
                                                      : String(visibleTracks.count) + " tracks")
                    }
                }
                .listStyle(.plain)
                if let message = library.message, availability != .all { Text(message).font(.footnote).padding(8) }
            }
        }
    }

    @ViewBuilder
    private var accountStatus: some View {
        if selectedTab != .collection {
            if let error {
                VStack(alignment: .leading, spacing: 4) {
                    Text(selectedTab.rawValue + " couldn’t refresh. " + (showingWebsite ? "Showing the website collection." : "Showing the last loaded tracks."))
                        .font(.subheadline)
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        if reconnectNeeded { Button("Reconnect") { showAuth = true } }
                        Button("Retry") { reload += 1 }
                        Button("Collection") { selectedTab = .collection }
                    }.font(.caption.bold())
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.vertical, 4)
            } else if showingWebsite {
                Text(loading ? "Updating " + selectedTab.rawValue.lowercased() + "…" : "No tracks in " + selectedTab.rawValue.lowercased() + ". Showing the website collection.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            }
        }
    }

    private func trackRow(_ track: SoundCloudTrack, queue visibleTracks: [SoundCloudTrack]) -> some View {
        let copy = libraryCopy(for: track)
        return HStack(spacing: 6) {
            Button {
                if let copy {
                    playLibraryCopy(copy)
                } else {
                    self.queue = visibleTracks
                    selectedTrack = track
                }
            } label: {
                HStack(spacing: 14) {
                    AsyncImage(url: track.artworkURL.flatMap(URL.init(string:))) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.orange.opacity(0.12).overlay { Image(systemName: "waveform").foregroundStyle(.orange) }
                    }
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title).font(.headline).lineLimit(2)
                        Text(track.user?.username ?? "SoundCloud").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if copy != nil {
                    Button("Play on SoundCloud", systemImage: "waveform") {
                        self.queue = visibleTracks
                        selectedTrack = track
                    }
                }
            }
            if let copy {
                if library.saved.contains(copy.id) {
                    Button { playLibraryCopy(copy) } label: { Image(systemName: "checkmark.circle.fill") }
                        .tint(.green)
                        .accessibilityLabel("Play downloaded copy of " + track.title)
                } else if library.pending.contains(copy.id) {
                    ProgressView().accessibilityLabel("Downloading " + track.title)
                } else {
                    Button { library.download(copy) } label: { Image(systemName: "arrow.down.circle") }
                        .disabled(!library.ready)
                        .accessibilityLabel("Download " + track.title)
                }
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 3)
    }

    private func restoreIfNeeded() {
        guard shouldRestorePlayback, let state = restoredState,
              let track = PlaybackStateManager.shared.getSoundCloudTrack(from: state) else { return }
        queue = tracks.contains(where: { $0.id == track.id }) ? tracks : [track]
        selectedTrack = track
        shouldRestorePlayback = false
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
