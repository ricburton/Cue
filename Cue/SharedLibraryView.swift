import SwiftUI
import AVKit
import ImageIO

struct SharedLibraryView: View {
    var resumeTitle: String?
    var onResume: (() -> Void)?
    var onSelect: () -> Void = {}
    @ObservedObject private var catalog = MediaCatalogStore.shared
    @ObservedObject private var transfers = CatalogMediaTransfer.shared
    @ObservedObject private var momentsSync = MomentsSyncClient.shared
    /// Positions synced from other devices can offer a newer place to continue.
    @ObservedObject private var bookmarks = BookmarkManager.shared
    @State private var showMomentsBackup = false
    @State private var selectedItem: CatalogMediaItem?
    @State private var filter: CatalogLibraryFilter = .all
    @State private var search = ""
    @State private var artworkRefresh = 0
    @Namespace private var playerNamespace

    private var presentation: CatalogLibraryPresentation {
        CatalogLibraryPresentation(items: catalog.items, updates: catalog.availableUpdates,
                                   savedItems: transfers.savedItems, filter: filter, search: search,
                                   isRefreshing: catalog.isRefreshing,
                                   hasCompletedInitialRefresh: catalog.hasCompletedInitialRefresh,
                                   hasRefreshError: catalog.message != nil,
                                   hasRestoredSavedInventory: transfers.hasRestoredSavedInventory)
    }

    var body: some View {
        // Filtering and searching every item once per render, not once per use.
        let presentation = self.presentation
        NavigationStack {
            List {
                Section {
                    Button { showMomentsLibrary = true } label: {
                        HStack {
                            Label("Moments", systemImage: "heart")
                            Spacer()
                            Text("\(bookmarks.bookmarks.count)").foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("moments.library.open")
                    Button { showListening = true } label: { ListeningSummaryRow() }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("listening.stats.open")
                    Button { showMomentsBackup = true } label: {
                        Label(momentsSync.statusText, systemImage: momentsSync.statusSymbol)
                            .font(.subheadline)
                    }
                    .accessibilityIdentifier("moments.backup.open")
                }
                Section {
                    Picker("Media", selection: $filter) {
                        ForEach(CatalogLibraryFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("catalog.filter")
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))

                if let onResume, search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, filter == .all {
                    Section {
                        Button(action: onResume) {
                            HStack(spacing: 12) {
                                Image(systemName: "play.circle.fill").font(.title2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Continue playback").font(.subheadline.weight(.semibold))
                                    if let resumeTitle { Text(resumeTitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("catalog.resume")
                    }
                }

                if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, filter == .all {
                    Section {
                        RecentlyPlayedShelf { item in select(item) }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 0))
                    Section {
                        RediscoverShelf { item in select(item) }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 0))
                }

                if catalog.message != nil && !catalog.items.isEmpty {
                    Section {
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(catalog.isRefreshing ? "Refreshing library…" : "Showing your last library")
                                    .font(.subheadline)
                                Text("Saved mixes are available offline.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            refreshButton
                        }
                    }
                    .accessibilityIdentifier("catalog.cachedNotice")
                }

                let namedMoments = matchingNamedMoments()
                if !namedMoments.isEmpty {
                    Section("Moments") {
                        ForEach(namedMoments, id: \.moment.id) { match in
                            Button { play(match.item, at: match.moment.timestamp) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "heart.fill").foregroundStyle(.pink)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(match.name).font(.body.weight(.semibold)).lineLimit(1)
                                        Text("\(MiniPlayerView.clock(match.moment.timestamp)) · \(match.item.title)")
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "play.fill").font(.caption).foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let empty = presentation.emptyState {
                    emptyState(empty)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("catalog.empty")
                } else {
                    Section {
                        ForEach(sort.apply(presentation.items, hasHistory: hasHistory)) { item in
                            Button { select(item) } label: { CatalogLibraryRow(item: item, artworkRefresh: artworkRefresh) }
                                .buttonStyle(.plain)
                                .swipeActions(edge: .trailing) {
                                    if transfers.isDownloaded(item) {
                                        Button("Remove Download", systemImage: "trash", role: .destructive) { remove(item) }
                                    } else if transfers.localURL(for: item) == nil {
                                        Button("Save", systemImage: "arrow.down.circle") { transfers.startSaving(item) }
                                            .tint(.accentColor)
                                    }
                                }
                                .contextMenu {
                                    Button("Play", systemImage: "play.fill") { select(item) }
                                    if item.kind == .audio {
                                        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                                            NowPlayingSession.shared.enqueue(item.audioFile, next: true)
                                        }
                                        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") {
                                            NowPlayingSession.shared.enqueue(item.audioFile, next: false)
                                        }
                                    }
                                    if transfers.isDownloaded(item) {
                                        Button("Remove Download", systemImage: "trash", role: .destructive) { remove(item) }
                                    } else if transfers.localURL(for: item) == nil {
                                        Button("Save for Offline", systemImage: "arrow.down.circle") { transfers.startSaving(item) }
                                    }
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityHint("Plays this mix and saves it for offline playback.")
                                .accessibilityIdentifier("catalog.item.\(item.id)")
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Tap a mix to play. It saves automatically for offline playback, including over mobile data.")
                            if transfers.downloadedBytes > 0 {
                                Text("Saved mixes use \(ByteCountFormatter.string(fromByteCount: transfers.downloadedBytes, countStyle: .file)) on this iPhone. Swipe a mix to remove it.")
                            }
                        }
                    }
                }

                if !presentation.updates.isEmpty {
                    Section {
                        ForEach(presentation.updates) { update in
                            Button { select(update) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(update.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                    Label("Play latest version", systemImage: "play.fill").font(.subheadline)
                                    LocalMediaBadge(item: update)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("catalog.update.\(update.id)")
                        }
                    } header: {
                        Text("New versions")
                    } footer: {
                        Text("The version already saved stays available until the new one is ready.")
                    }
                }
            }
            .listSectionSpacing(16)
            .onReceive(catalog.$requestedPlaybackID) { id in
                if let id { openRequestedItem(id) }
            }
            .onChange(of: catalog.items) { _, _ in openRequestedItem() }
            .onChange(of: catalog.isRefreshing) { _, refreshing in
                // Retry artwork that was unavailable offline after a successful refresh.
                if !refreshing && catalog.message == nil { artworkRefresh += 1 }
            }
            .navigationTitle("Library")
            .searchable(text: $search, prompt: "Search mixes")
            .refreshable { await catalog.refresh() }
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button("Shuffle", systemImage: "shuffle") { shuffle(presentation.items) }
                        .disabled(presentation.items.isEmpty)
                        .accessibilityIdentifier("catalog.shuffle")
                    Menu {
                        Picker("Sort", selection: $sort) {
                            ForEach(CatalogLibrarySort.allCases) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                    .accessibilityIdentifier("catalog.sort")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showSettings = true }
                        .accessibilityIdentifier("cue.settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if catalog.isRefreshing {
                        ProgressView().accessibilityLabel("Refreshing library")
                    } else {
                        Button("Refresh library", systemImage: "arrow.clockwise") { refresh() }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("catalog.refresh")
                    }
                }
            }
            .sheet(isPresented: $showMomentsBackup) { MomentsSyncSettingsView() }
            .sheet(isPresented: $showSettings) { CueSettingsView() }
            .onChange(of: selectedItem) { closed, next in
                // A playing video mix keeps going as audio after its player closes.
                if let closed, closed.kind == .video, closed.id != next?.id,
                   next != nil || !NowPlayingSession.shared.continueVideoAsAudio(closed) {
                    // It stopped with the video (or another mix replaced it): so do its highlights,
                    // which otherwise carry on as audio.
                    HighlightsMode.shared.stop(identifier: closed.libraryID)
                }
            }
            .navigationDestination(isPresented: $showListening) { ListeningStatsView() }
            .navigationDestination(isPresented: $showMomentsLibrary) {
                MomentsLibraryView { item, time in play(item, at: time) }
            }
            #if DEBUG && targetEnvironment(simulator)
            .task {
                if ProcessInfo.processInfo.environment["CUE_OPEN_MOMENTS"] != nil { showMomentsLibrary = true }
                if ProcessInfo.processInfo.environment["CUE_OPEN_LISTENING"] != nil { showListening = true }
                if ProcessInfo.processInfo.environment["CUE_OPEN_SETTINGS"] != nil { showSettings = true }
            }
            #endif
            .alert("Can't Remove While Playing", isPresented: Binding(get: { removalRefused != nil }, set: { if !$0 { removalRefused = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Stop \(removalRefused?.title ?? "this mix") first, then remove its download.")
            }
            .fullScreenCover(item: $selectedItem) { item in
                if item.kind == .audio {
                    AudioPlayerView(file: item.audioFile,
                                    allFiles: catalog.items.filter { $0.kind == .audio }.map(\.audioFile),
                                    onDismiss: { selectedItem = nil },
                                    onFileChange: { selectedItem = $0.catalogItem })
                } else {
                    VideoPlayerExpandedView(video: item.videoItem,
                                            allVideos: catalog.items.filter { $0.kind == .video }.map(\.videoItem),
                                            namespace: playerNamespace, isDismissing: .constant(false),
                                            onDismiss: { selectedItem = nil }, onVideoEnd: { ended in playNextVideo(after: ended) },
                                            usesSystemDismissal: true)
                }
            }
        }
    }

    @ViewBuilder private var refreshButton: some View {
        Button(catalog.isRefreshing ? "Refreshing…" : "Retry") { refresh() }
            .font(.subheadline)
            .disabled(catalog.isRefreshing)
    }

    @ViewBuilder private func emptyState(_ state: CatalogLibraryPresentation.EmptyState) -> some View {
        switch state {
        case .loading, .loadingSaved:
            VStack(spacing: 12) {
                ProgressView()
                Text(state == .loadingSaved ? "Checking saved mixes…" : "Loading library…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 64)
        case .unavailable:
            ContentUnavailableView {
                Label("Library unavailable", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection and try again. Imported media is still in Videos and Audio.")
            } actions: { refreshButton }
        case .empty:
            ContentUnavailableView {
                Label("No mixes yet", systemImage: "play.rectangle")
            } description: { Text("Mixes will appear here when they are available.")
            } actions: { Button("Refresh library") { refresh() } }
        case .noSaved:
            ContentUnavailableView {
                Label("Nothing saved yet", systemImage: "arrow.down.circle")
            } description: {
                Text("Play a mix and Cue saves it automatically for offline playback.")
            } actions: { Button("Browse mixes") { filter = .all } }
        case .noMatches(let query):
            ContentUnavailableView {
                Label("No matches", systemImage: "magnifyingglass")
            } description: {
                Text(filter == .all ? "No mixes match “\(query)”." : "No mixes match “\(query)” in \(filter.rawValue).")
            } actions: { Button("Clear search") { search = "" } }
        case .noKind(let kind):
            ContentUnavailableView {
                Label(kind == .audio ? "No audio mixes" : "No video mixes", systemImage: kind == .audio ? "headphones" : "video")
            } description: { Text("Browse the other mixes in the library.")
            } actions: { Button("Show all mixes") { filter = .all } }
        }
    }

    private func refresh() { Task { await catalog.refresh() } }
    @State private var removalRefused: CatalogMediaItem?
    @State private var showMomentsLibrary = false
    @State private var showListening = false
    @State private var showSettings = false
    @AppStorage("catalogLibrarySort") private var sort: CatalogLibrarySort = .catalog

    /// While searching: named moments whose name matches, on catalog mixes (at most 8).
    private func matchingNamedMoments() -> [(moment: VideoBookmark, name: String, item: CatalogMediaItem)] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let byLibraryID = Dictionary(catalog.items.map { ($0.libraryID, $0) }, uniquingKeysWith: { first, _ in first })
        return bookmarks.bookmarks.compactMap { moment in
            guard let name = bookmarks.name(for: moment), name.localizedCaseInsensitiveContains(query),
                  let item = byLibraryID[MomentsMediaIdentity.canonicalIdentifier(moment.videoIdentifier)] else { return nil }
            return (moment, name, item)
        }
        .sorted { $0.moment.createdAt > $1.moment.createdAt }
        .prefix(8).map { $0 }
    }

    private func hasHistory(_ item: CatalogMediaItem) -> Bool {
        bookmarks.getPlaybackProgress(videoIdentifier: item.libraryID) > 5 || bookmarks.momentCount(for: item.libraryID) > 0
    }

    /// Shuffle: a mix you haven't started yet if there is one, from what's listed.
    private func shuffle(_ items: [CatalogMediaItem]) {
        let fresh = items.filter { !hasHistory($0) }
        if let pick = (fresh.isEmpty ? items : fresh).randomElement() { select(pick) }
    }

    /// A video mix that finishes continues with the next video in the catalog, as audio does.
    private func playNextVideo(after ended: VideoItem) {
        selectedItem = nil
        let videos = catalog.items.filter { $0.kind == .video }
        guard CuePreferences.autoplayNext,
              let index = videos.firstIndex(where: { $0.libraryID == ended.id }), index + 1 < videos.count,
              !SleepTimer.shared.consumeEndOfMix() else { return }
        let next = videos[index + 1]
        // Let the finished player's cover finish closing before presenting the next one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if selectedItem == nil { select(next) }
        }
    }

    private func remove(_ item: CatalogMediaItem) {
        Task {
            // Playing in the background (mini player): stop it, then remove.
            let session = NowPlayingSession.shared
            if session.file?.catalogItem?.hasSameContent(as: item) == true {
                session.stop()
                try? await Task.sleep(for: .milliseconds(500)) // let the player release its reader
            }
            if !(await transfers.removeSaved(item)) { removalRefused = item }
        }
    }

    /// Plays a mix from a moment: the background player seeks; otherwise the saved position
    /// is set so the full player opens there.
    private func play(_ item: CatalogMediaItem, at time: TimeInterval) {
        let session = NowPlayingSession.shared
        if session.file?.catalogItem?.hasSameContent(as: item) == true {
            session.seek(to: time)
        } else {
            bookmarks.savePlaybackProgress(videoIdentifier: item.libraryID, timestamp: time)
        }
        select(item)
    }

    private func select(_ item: CatalogMediaItem) {
        if item.kind == .video { NowPlayingSession.shared.prepareVideoReopen(item) }
        // Opened by hand: it no longer needs to wait in the queue.
        if item.kind == .audio { NowPlayingSession.shared.removeFromQueue(item.audioFile) }
        onSelect()
        if item.kind == .audio { transfers.startSaving(item) }
        selectedItem = item
    }
    private func openRequestedItem(_ requestedID: String? = nil) {
        guard !NowPlayingSession.shared.rootPlayerPresented,
              let id = requestedID ?? catalog.requestedPlaybackID,
              let item = catalog.items.first(where: { $0.id == id }) else { return }
        catalog.requestedPlaybackID = nil
        select(item)
        #if DEBUG && targetEnvironment(simulator)
        // CUE_MEDIA_PRESENT_CLOSE_AFTER=<seconds>: close the player again (exercises the
        // mini-player handoff without touch input).
        if let after = ProcessInfo.processInfo.environment["CUE_MEDIA_PRESENT_CLOSE_AFTER"].flatMap(Double.init) {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(after))
                selectedItem = nil
            }
        }
        #endif
    }
}

private struct CatalogLibraryRow: View {
    let item: CatalogMediaItem
    let artworkRefresh: Int
    /// Positions update from playback here and from moments sync (e.g. the Mac).
    @ObservedObject private var bookmarks = BookmarkManager.shared

    /// Seconds played when the mix is partway through, else nil.
    private var played: TimeInterval? {
        let position = bookmarks.getPlaybackProgress(videoIdentifier: item.libraryID)
        guard item.duration > 0, position > 5, position < item.duration - 10 else { return nil }
        return position
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if item.kind == .video {
                CatalogArtworkView(item: item, refresh: artworkRefresh)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .bottomTrailing) {
                        Label(String(format: "%d:%02d", Int(item.duration) / 60, Int(item.duration) % 60), systemImage: "play.fill")
                            .font(.caption.weight(.semibold)).padding(8)
                            .background(.ultraThinMaterial, in: Capsule()).padding(8)
                    }
                    .accessibilityHidden(true)
            }
            HStack(spacing: 12) {
            if item.kind == .audio {
                CatalogArtworkView(item: item, refresh: artworkRefresh)
                .frame(width: 72, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.headline).lineLimit(2)
                if let artist = item.artist, !artist.isEmpty {
                    Text(artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Text("\(item.kind == .audio ? "Audio" : "Video") · \(ByteCountFormatter.string(fromByteCount: item.byteSize, countStyle: .file))")
                    .font(.caption).foregroundStyle(.secondary)
                if let played {
                    HStack(spacing: 8) {
                        ProgressView(value: played, total: item.duration)
                            .tint(.pink)
                            .frame(maxWidth: 120)
                        Text("\(Int((item.duration - played) / 60)) min left")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(Int((item.duration - played) / 60)) minutes left")
                }
            }
            Spacer(minLength: 0)
            LocalMediaBadge(item: item)
            Image(systemName: "play.fill").font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

struct CatalogArtworkView: View {
    let item: CatalogMediaItem
    let refresh: Int
    @State private var image: UIImage?
    @State private var imageIdentity: String?
    private var identity: String { item.sha256 + "|" + (item.artworkURL?.absoluteString ?? "") }
    var body: some View {
        ZStack {
            if let image, imageIdentity == identity { Image(uiImage: image).resizable().scaledToFill() }
            else { GeneratedMixArtworkView(seed: item.sha256, title: item.title, artist: item.artist) }
        }
        .clipped()
        .task(id: identity + "|\(refresh)") {
            guard imageIdentity != identity || image == nil else { return }
            // Recycled rows reuse the decoded image instead of decoding again.
            if let cached = CatalogArtworkImages.cache.object(forKey: identity as NSString) {
                image = cached
                imageIdentity = identity
                return
            }
            guard let data = await CatalogArtworkCache.shared.data(for: item), !Task.isCancelled,
                  let decoded = await CatalogArtworkImages.decode(data), !Task.isCancelled else { return }
            CatalogArtworkImages.cache.setObject(decoded, forKey: identity as NSString)
            image = decoded
            imageIdentity = identity
        }
    }
}

/// Decoded library artwork, shared by every row.
nonisolated enum CatalogArtworkImages {
    static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 150
        return cache
    }()

    /// Off the main actor: a 720 px decode per row was stuttering list scrolling.
    @concurrent static func decode(_ data: Data) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 720,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: thumbnail)
    }
}
