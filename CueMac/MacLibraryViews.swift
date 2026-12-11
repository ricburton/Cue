//
//  MacLibraryViews.swift
//  CueMac
//
//  Sidebar, mix grid and the moments collection.
//

import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Video first, then audio, then everything.
enum SidebarItem: Hashable {
    case videos, audio, all, downloaded, cueMixes, youtube, soundcloud, spotify, continueWatching, rediscover, moments, listening
}

enum GridKind {
    case videos, audio, all, downloaded, cueMixes, youtube, soundcloud, continueWatching, rediscover

    var title: String {
        switch self {
        case .audio: return "Audio"
        case .all: return "All"
        case .downloaded: return "Downloaded"
        case .cueMixes: return "Cue Mixes"
        case .youtube: return "YouTube"
        case .soundcloud: return "SoundCloud"
        case .videos: return "Videos"
        case .continueWatching: return "Continue"
        case .rediscover: return "Rediscover"
        }
    }
}

struct MacRootView: View {
    @EnvironmentObject private var library: MacLibrary
    @EnvironmentObject private var player: MacPlayer
    /// The Continue page and each shelf's hero follow progress synced from other devices.
    @ObservedObject private var bookmarks = BookmarkManager.shared
    @Binding var showMomentsBackup: Bool
    @State private var selection: SidebarItem? = .videos
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var search = ""
    @AppStorage("macLibrarySort") private var librarySort = "original"

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(selection: $selection, showMomentsBackup: $showMomentsBackup)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220)
        } detail: {
            if player.mix != nil && !player.isMinimized {
                MacPlayerScreen()
            } else {
                switch selection ?? .videos {
                case .videos:
                    grid(.videos, library.videos)
                case .audio:
                    grid(.audio, library.audioMixes)
                case .all:
                    grid(.all, library.allMedia)
                case .downloaded:
                    grid(.downloaded, library.downloadedMixes)
                case .cueMixes:
                    MixGridView(kind: .cueMixes, mixes: filtered(library.cueMixes))
                case .youtube:
                    grid(.youtube, library.youTubeMixes)
                case .soundcloud:
                    grid(.soundcloud, library.soundCloudMixes)
                case .spotify:
                    SpotifyLibraryView(beforePlayback: { player.close() })
                case .continueWatching:
                    MixGridView(kind: .continueWatching, mixes: filtered(library.inProgress))
                case .rediscover:
                    MacRediscoverPage(search: search)
                case .moments:
                    MomentsView(search: search)
                case .listening:
                    ListeningStatsView()
                }
            }
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search")
        .toolbar {
            ToolbarItem {
                Menu {
                    Picker("Sort library", selection: $librarySort) {
                        Text("Default order").tag("original")
                        Text("Title A–Z").tag("title")
                        Text("Shortest first").tag("shortest")
                        Text("Longest first").tag("longest")
                    }
                } label: { Label("Sort library", systemImage: "arrow.up.arrow.down") }
                .help("Sort media shelves by title or duration")
            }
        }
        .onChange(of: player.mix?.id) { _, id in
            withAnimation { columns = id == nil || player.isMinimized ? .all : .detailOnly }
        }
        .onChange(of: player.isMinimized) { _, minimized in
            withAnimation { columns = minimized || player.mix == nil ? .all : .detailOnly }
        }
        .safeAreaInset(edge: .bottom) {
            if player.mix != nil && player.isMinimized { MacNowPlayingBar() }
        }
        .task { await library.start() }
        .fileImporter(isPresented: $library.showImporter, allowedContentTypes: [.audiovisualContent, .folder],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await library.addFiles(urls) } }
        }
        .dropDestination(for: URL.self) { urls, _ in
            Task { await library.addFiles(urls) }
            return true
        }
    }

    /// Each main page leads with its most recently played item.
    private func grid(_ kind: GridKind, _ mixes: [MacMix]) -> MixGridView {
        let ids = Set(mixes.map(\.id))
        let hero = search.isEmpty ? library.inProgress.first { ids.contains($0.id) } : nil
        return MixGridView(kind: kind, mixes: filtered(mixes), hero: hero)
    }

    private func filtered(_ mixes: [MacMix]) -> [MacMix] {
        let matches = search.isEmpty ? mixes : mixes.filter { $0.title.localizedCaseInsensitiveContains(search) }
        guard librarySort != "original" else { return matches }
        return matches.sorted { a, b in
            if librarySort == "title" {
                let order = a.title.localizedStandardCompare(b.title)
                return order == .orderedSame ? a.id < b.id : order == .orderedAscending
            }
            let aKnown = a.duration.isFinite && a.duration > 0
            let bKnown = b.duration.isFinite && b.duration > 0
            if aKnown != bKnown { return aKnown }
            if aKnown && a.duration != b.duration {
                return librarySort == "shortest" ? a.duration < b.duration : a.duration > b.duration
            }
            return a.id < b.id
        }
    }
}

/// Mixes no device has played for three weeks (or ever); ones with moments first. The order
/// changes daily but holds within a day (same rule as the iPhone's shelf). Observes the
/// listening log so newly played or synced listening drops a mix off the page.
private struct MacRediscoverPage: View {
    @EnvironmentObject private var library: MacLibrary
    @ObservedObject private var bookmarks = BookmarkManager.shared
    @ObservedObject private var log = ListeningLog.shared
    let search: String

    var body: some View {
        MixGridView(kind: .rediscover, mixes: mixes)
    }

    private var mixes: [MacMix] {
        let cutoff = Date().addingTimeInterval(-21 * 86_400)
        let today = ListeningLog.dayKey(Date())
        func seed(_ text: String) -> UInt64 {
            (today + text).utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        }
        return library.allMedia
            .filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
            .filter { mix in
                let played = [bookmarks.playbackProgressDate(videoIdentifier: mix.id), log.lastListened(mix: mix.id)].compactMap { $0 }.max()
                return played.map { $0 <= cutoff } ?? true
            }
            .map { ($0, bookmarks.momentCount(for: $0.id) > 0, seed($0.id)) }
            .sorted { $0.1 != $1.1 ? $0.1 : $0.2 < $1.2 }
            .prefix(24)
            .map(\.0)
    }
}

// MARK: - Sidebar

private struct SidebarView: View {
    @EnvironmentObject private var library: MacLibrary
    @EnvironmentObject private var downloads: YouTubeDownloads
    @ObservedObject private var bookmarks = BookmarkManager.shared
    @ObservedObject private var momentsSync = MomentsSyncClient.shared
    @ObservedObject private var musicBackup = MacMusicBackup.shared
    @State private var showMusicBackup = false
    @Binding var selection: SidebarItem?
    @Binding var showMomentsBackup: Bool

    var body: some View {
        List(selection: $selection) {
            Section("Watch & Listen") {
                Label("Videos", systemImage: "film")
                    .badge(library.videos.count)
                    .tag(SidebarItem.videos)
                Label("Audio", systemImage: "waveform")
                    .badge(library.audioMixes.count)
                    .tag(SidebarItem.audio)
                Label("All", systemImage: "square.grid.2x2")
                    .badge(library.allMedia.count)
                    .tag(SidebarItem.all)
            }

            Section("Library") {
                Label("Downloaded", systemImage: "arrow.down.circle.fill")
                    .badge(library.downloadedMixes.count)
                    .tag(SidebarItem.downloaded)
                    .accessibilityIdentifier("library.downloaded")
                Label("YouTube", systemImage: "play.rectangle")
                    .badge(library.youTubeMixes.count)
                    .tag(SidebarItem.youtube)
                Label("SoundCloud", systemImage: "waveform")
                    .badge(library.soundCloudMixes.count)
                    .tag(SidebarItem.soundcloud)
                Label("Spotify", systemImage: "music.note.list")
                    .tag(SidebarItem.spotify)
                Label("Cue Mixes", systemImage: "icloud")
                    .badge(library.cueMixes.count)
                    .tag(SidebarItem.cueMixes)
                Label("Continue", systemImage: "clock.arrow.circlepath")
                    .tag(SidebarItem.continueWatching)
                Label("Rediscover", systemImage: "binoculars")
                    .tag(SidebarItem.rediscover)
                Label("Moments", systemImage: "heart")
                    .badge(bookmarks.bookmarks.filter { library.mix(withID: $0.videoIdentifier) != nil }.count)
                    .tag(SidebarItem.moments)
                Label("Your Listening", systemImage: "chart.bar")
                    .tag(SidebarItem.listening)
            }

            Section("Backup") {
                Button { showMusicBackup = true } label: {
                    Label(musicBackup.status, systemImage: "externaldrive.badge.checkmark")
                        .font(.callout)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("musicBackup.open")
                .sheet(isPresented: $showMusicBackup) { MacMusicBackupView() }
                Button { showMomentsBackup = true } label: {
                    Label(momentsSync.statusText, systemImage: momentsSync.statusSymbol)
                        .font(.callout)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("moments.backup.open")
                .help("Open moments backup and sync settings")
            }

            Section("Sources") {
                Button { downloads.isPresented = true } label: {
                    Label("Download from Link…", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.plain)
                .badge(downloads.activeCount)
                .accessibilityIdentifier("downloads.open")
                if library.hasPhotosAccess {
                    Label("Photos", systemImage: "photo.on.rectangle")
                } else {
                    Button {
                        Task { await library.requestPhotosAccess() }
                    } label: {
                        Label("Connect Photos…", systemImage: "photo.badge.plus")
                    }
                    .buttonStyle(.plain)
                }
                Label("Movies", systemImage: "film.stack")
                    .contextMenu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([MacLibrary.moviesFolder]) }
                    }
                ForEach(library.folders, id: \.self) { folder in
                    Label(folder.lastPathComponent, systemImage: folder.hasDirectoryPath ? "folder" : "film")
                        .contextMenu {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                            Button("Remove from Cue") { library.removeFolder(folder) }
                        }
                }
                Button {
                    library.showImporter = true
                } label: {
                    Label("Add Videos or Folder…", systemImage: "plus")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
    }
}

// MARK: - Grid

struct MixGridView: View {
    @EnvironmentObject private var library: MacLibrary
    @EnvironmentObject private var downloads: YouTubeDownloads
    @EnvironmentObject private var player: MacPlayer
    @ObservedObject private var serverCatalog = MacServerCatalog.shared
    let kind: GridKind
    let mixes: [MacMix]
    var hero: MacMix?

    private var title: String { kind.title }

    var body: some View {
        Group {
            if mixes.isEmpty && hero == nil {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if let hero {
                            ResumeHero(mix: hero, caption: hero.hasVideo ? "CONTINUE WATCHING" : "CONTINUE LISTENING")
                            Text(kind == .audio || kind == .soundcloud ? "All Audio" : kind == .videos || kind == .youtube ? "All Videos" : "Everything")
                                .font(.title2.weight(.bold))
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 230, maximum: 340), spacing: 22)], spacing: 26) {
                            ForEach(mixes) { MixCard(mix: $0) }
                        }
                    }
                    .padding(24)
                }
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .safeAreaInset(edge: .top, spacing: 0) {
            if (kind == .videos || kind == .audio || kind == .all), library.minimumDuration > 0 {
                HStack {
                    Text("Minimum length: " + formatClock(library.minimumDuration))
                    Spacer()
                    Button("Show any length") { library.minimumDuration = 0 }
                }
                .padding(.horizontal, 24).padding(.vertical, 8)
                .background(.bar)
            }
            if (kind == .videos || kind == .audio || kind == .all),
               !library.isLoading, library.checkingCount == 0, library.uncheckedMusicCount > 0 {
                HStack(spacing: 12) {
                    Image(systemName: "waveform")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(library.uncheckedMusicCount == 1
                             ? "1 file still needs a music check."
                             : "\(library.uncheckedMusicCount) files still need a music check.")
                            .font(.callout.weight(.medium))
                        Text("Your files are kept. Retry when they’re available.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Retry music check") { Task { await library.checkForMusic() } }
                        .help("Check available local videos for music without downloading originals")
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.bar)
            }
            if (kind == .videos || kind == .audio || kind == .all), let error = serverCatalog.lastError {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.icloud")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Couldn’t refresh the Cue server.")
                            .font(.callout.weight(.medium))
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if serverCatalog.isRefreshing { ProgressView().controlSize(.small) }
                    Button("Retry") { Task { await MacServerLibrary.shared.retryCatalog() } }
                        .disabled(serverCatalog.isRefreshing)
                        .help("Refresh the Cue server library")
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
        .toolbar {
            if kind != .downloaded && kind != .cueMixes && kind != .continueWatching && kind != .rediscover && kind != .youtube && kind != .soundcloud {
            ToolbarItem {
                Menu {
                    Picker("Longer than", selection: $library.minimumDuration) {
                        ForEach(MacLibrary.durationChoices, id: \.seconds) { Text($0.label).tag($0.seconds) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label("Minimum length", systemImage: "line.3.horizontal.decrease.circle")
                }
                .help("Only show mixes longer than…")
            }
            }
            ToolbarItem {
                Button("Shuffle", systemImage: "shuffle") { shuffle() }
                    .disabled(mixes.isEmpty)
                    .help("Play a mix you haven't started yet")
            }
            ToolbarItem {
                Menu {
                    Button("Download from Link…") { downloads.isPresented = true }
                    Button("Add Videos or Folder…") { library.showImporter = true }
                } label: { Label("Add", systemImage: "plus") }
                    .help("Download from YouTube or SoundCloud, or add local media")
            }
        }
    }

    /// A mix from this page with no saved position or moments yet, else any.
    private func shuffle() {
        let moments = BookmarkManager.shared
        let fresh = mixes.filter {
            !moments.hasPlaybackProgress(videoIdentifier: $0.id) && moments.momentCount(for: $0.id) == 0
        }
        guard let pick = (fresh.isEmpty ? mixes : fresh).randomElement() else { return }
        Task { await player.open(pick, library: library) }
    }

    private var subtitle: String {
        guard !mixes.isEmpty else { return "" }
        let cloud = mixes.filter(\.needsCloudDownload).count
        let local = formatHours(mixes.reduce(0) { $0 + $1.duration })
        let checking = library.checkingCount > 0 ? " · checking \(library.checkingCount) for music" : ""
        let singular = kind == .videos || kind == .youtube ? "video" : kind == .soundcloud ? "track" : kind == .all ? "item" : "mix"
        let noun = mixes.count == 1 ? singular : singular + (singular == "mix" ? "es" : "s")
        if kind == .downloaded { return "\(mixes.count) \(noun) · \(local) · Available offline" }
        return "\(mixes.count) \(noun) · \(local)" + (cloud > 0 ? " · \(cloud) in iCloud" : "") + checking
    }

    @ViewBuilder private var emptyState: some View {
        if kind == .downloaded && !library.isLoading {
            ContentUnavailableView("No downloaded music yet", systemImage: "arrow.down.circle",
                                   description: Text("Music appears here once it is saved on this Mac and ready to play offline. Check Backup for download progress."))
        } else if (kind == .youtube || kind == .soundcloud) && !library.isLoading {
            ContentUnavailableView {
                Label(kind == .soundcloud ? "Your SoundCloud tracks" : "Your YouTube videos",
                      systemImage: kind == .soundcloud ? "waveform" : "play.rectangle")
            } description: {
                Text(kind == .soundcloud
                     ? "Paste a SoundCloud track or playlist link to save it on this Mac and back it up to Cue."
                     : "Paste a YouTube video or playlist link to save it on this Mac and back it up to Cue.")
            } actions: {
                Button("Download from Link…") { downloads.isPresented = true }
                    .buttonStyle(.borderedProminent)
            }
        } else if library.isLoading || library.checkingCount > 0 {
            Text(library.isLoading ? "Finding your media…" : "Checking \(library.checkingCount) videos for music…")
                .foregroundStyle(.secondary)
        } else if kind == .rediscover {
            ContentUnavailableView("You've played everything lately", systemImage: "binoculars",
                                   description: Text("Mixes nobody has played for three weeks show up here."))
        } else if kind == .continueWatching {
            ContentUnavailableView("Nothing in progress", systemImage: "clock",
                                   description: Text("Mixes you start will appear here so you can pick up where you left off."))
        } else if kind == .videos {
            ContentUnavailableView("No video mixes yet", systemImage: "film",
                                   description: Text("DJ sets and live performances with video appear here. Add them to iCloud Drive › Cue Mixes."))
        } else {
            ContentUnavailableView {
                Label("No long mixes yet", systemImage: "film.stack")
            } description: {
                Text("Cue plays long videos and mixes. Connect your Photos library, or drop video files and folders here.")
            } actions: {
                if !library.hasPhotosAccess {
                    Button("Connect Photos") { Task { await library.requestPhotosAccess() } }
                        .buttonStyle(.borderedProminent)
                }
                Button("Add Videos or Folder…") { library.showImporter = true }
            }
        }
    }
}

private struct MixCard: View {
    @EnvironmentObject private var library: MacLibrary
    @EnvironmentObject private var player: MacPlayer
    @ObservedObject private var bookmarks = BookmarkManager.shared
    let mix: MacMix
    @State private var image: NSImage?
    @State private var hovering = false

    private var progress: Double {
        let seconds = bookmarks.getPlaybackProgress(videoIdentifier: mix.id)
        return mix.duration > 0 ? min(1, seconds / mix.duration) : 0
    }

    var body: some View {
        Button(action: play) {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { AnimatedArtwork(mix: mix, poster: image, fast: hovering) }
                .overlay {
                    if hovering {
                        ZStack {
                            Color.black.opacity(0.25)
                            Image(systemName: "play.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(.white)
                                .shadow(radius: 6)
                        }
                    }
                }
            .overlay(alignment: .bottomTrailing) {
                Group {
                    if mix.needsCloudDownload && mix.duration == 0 {
                        Image(systemName: "icloud.and.arrow.down")
                    } else if mix.needsCloudDownload {
                        Label(formatClock(mix.duration), systemImage: "icloud")
                    } else {
                        Text(mix.duration > 0 ? formatClock(mix.duration) : "Length unavailable")
                    }
                }
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 5))
                    .foregroundStyle(.white)
                    .padding(8)
            }
            .overlay(alignment: .topLeading) {
                let count = bookmarks.momentCount(for: mix.id)
                if count > 0 {
                    Label("\(count)", systemImage: "heart.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.pink.opacity(0.85), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(8)
                }
            }
            .overlay(alignment: .topTrailing) {
                if mix.isServer {
                    Image(systemName: "server.rack")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(.black.opacity(0.65), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(8)
                        .help(library.isAvailableOffline(mix) ? "Saved on this Mac. Available offline." : "From the Cue server. Plays while it saves for offline listening.")
                }
            }
            .overlay(alignment: .bottom) {
                if progress > 0.005 {
                    GeometryReader { proxy in
                        Rectangle().fill(.pink).frame(width: proxy.size.width * progress, height: 3)
                    }
                    .frame(height: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .scaleEffect(hovering ? 1.02 : 1)
            .shadow(color: .black.opacity(hovering ? 0.25 : 0.1), radius: hovering ? 10 : 4, y: 3)

            VStack(alignment: .leading, spacing: 2) {
                Text(mix.title).font(.headline).lineLimit(1)
                Text([mix.sourceName, mix.date?.formatted(date: .abbreviated, time: .omitted)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .onHover { over in withAnimation(.easeOut(duration: 0.15)) { hovering = over } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(mix.title), \(mix.duration > 0 ? formatClock(mix.duration) : "length unavailable")")
        .contextMenu {
            Button("Play") { play() }
            Button("Play from Start") { Task { await player.open(mix, at: 0, library: library) } }
            if player.mix != nil, player.mix?.id != mix.id {
                Button("Play Next") { player.playNext(mix) }
            }
            if case .file(let url) = mix.source {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Divider()
            if !mix.isCueMix && !mix.isServer && !MacServerLibrary.shared.standsIn(mix.id) {
                Button("Not a Mix") { library.setMusic(mix, false) }
            }
            Button("Hide from Cue") { library.hide(mix) }
        }
        .task(id: mix.id) { image = await library.thumbnail(for: mix) }
    }

    private func play() {
        Task { await player.open(mix, library: library) }
    }
}

/// Apple Music-style banner to pick the last mix back up.
private struct ResumeHero: View {
    @EnvironmentObject private var library: MacLibrary
    @EnvironmentObject private var player: MacPlayer
    @ObservedObject private var bookmarks = BookmarkManager.shared
    let mix: MacMix
    var caption = "CONTINUE LISTENING"
    @State private var image: NSImage?

    private var position: TimeInterval { bookmarks.getPlaybackProgress(videoIdentifier: mix.id) }

    var body: some View {
        let fraction = mix.duration > 0 ? min(1, position / mix.duration) : 0
        ZStack(alignment: .bottomLeading) {
            Color.black
            Artwork(image: image, seed: mix.id)
                .overlay(LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.35), .clear],
                                        startPoint: .leading, endPoint: .trailing))
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom))

            VStack(alignment: .leading, spacing: 10) {
                Text(caption)
                    .font(.caption.weight(.bold)).tracking(1.2)
                    .foregroundStyle(.white.opacity(0.7))
                Text(mix.title)
                    .font(.system(size: 28, weight: .bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: 560, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(heroDetail)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.75))
                HStack(spacing: 10) {
                    Button { Task { await player.open(mix, library: library) } } label: {
                        Label("Resume", systemImage: "play.fill")
                            .font(.headline)
                            .padding(.horizontal, 18).padding(.vertical, 9)
                            .background(.white, in: Capsule())
                            .foregroundStyle(.black)
                    }
                    .buttonStyle(.plain)
                    Button { Task { await player.open(mix, at: 0, library: library) } } label: {
                        Label("Start Over", systemImage: "arrow.counterclockwise")
                            .font(.headline)
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(.white.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
                Capsule().fill(.white.opacity(0.2))
                    .frame(width: 320, height: 4)
                    .overlay(alignment: .leading) { Capsule().fill(.pink).frame(width: 320 * fraction, height: 4) }
                    .padding(.top, 6)
            }
            .foregroundStyle(.white)
            .padding(28)
        }
        .frame(minHeight: 320)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 6)
        .task(id: mix.id) {
            image = await library.thumbnail(for: mix, at: position > 5 ? position : nil, maxSize: CGSize(width: 1600, height: 900))
        }
    }

    private var heroDetail: String {
        let left = max(0, mix.duration - position)
        let moments = bookmarks.bookmarks(for: mix.id).count
        return ["\(formatHours(left)) left", moments > 0 ? "\(moments) moments" : nil, mix.sourceName]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// Muted live preview: 3 s of video, jump 5 min, 3 s… looping through the body
/// of the mix. Cards start on different clips so they don't cut in lockstep. The poster shows
/// until the reel is ready, and for videos that would need a download.
/// Whether any Cue window is on screen; previews stop decoding while none is.
@MainActor
final class AppVisibility: ObservableObject {
    static let shared = AppVisibility()
    @Published private(set) var isVisible = true
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                let visible = NSApp.occlusionState.contains(.visible)
                if self?.isVisible != visible { self?.isVisible = visible }
            }
        }
    }
}

struct AnimatedArtwork: View {
    @EnvironmentObject private var library: MacLibrary
    @EnvironmentObject private var player: MacPlayer
    @ObservedObject private var visibility = AppVisibility.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let mix: MacMix
    let poster: NSImage?
    var fast = false
    @State private var reel: AVComposition?
    @State private var hasSlot = false
    @State private var isVisible = false

    var body: some View {
        ZStack {
            Artwork(image: poster, seed: mix.id)
            if let reel, hasSlot, !reduceMotion, visibility.isVisible, player.mix == nil {
                ReelPlayerView(composition: reel, rate: fast ? 2 : 1, seed: mix.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeIn(duration: 0.4), value: hasSlot && reel != nil)
        .task(id: "\(mix.id)|\(player.mix == nil)") {
            guard player.mix == nil else {
                PreviewSlots.shared.release(mix.id)
                hasSlot = false
                return
            }
            // Don't build reels for cards that are only scrolled past.
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, !reduceMotion else { return }
            let composition = await library.previewComposition(for: mix)
            guard !Task.isCancelled, let composition else { return }
            reel = composition
            hasSlot = PreviewSlots.shared.acquire(mix.id)
        }
        .onReceive(PreviewSlots.shared.released) {
            // Lazy grids can keep off-screen cells alive; only visible cards may take a slot.
            if isVisible, reel != nil, !hasSlot, !reduceMotion, player.mix == nil { hasSlot = PreviewSlots.shared.acquire(mix.id) }
        }
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            PreviewSlots.shared.release(mix.id)
            hasSlot = false
        }
    }
}

/// Caps how many previews decode at once; long mixes are often 4K.
@MainActor
final class PreviewSlots {
    static let shared = PreviewSlots()
    private let limit = 3
    private var active = Set<String>()

    func acquire(_ id: String) -> Bool {
        if active.contains(id) { return true }
        guard active.count < limit else { return false }
        active.insert(id)
        return true
    }

    /// Fires when a slot frees so cards that missed out can start their preview.
    let released = PassthroughSubject<Void, Never>()

    func release(_ id: String) {
        if active.remove(id) != nil { released.send() }
    }
}

private struct ReelPlayerView: NSViewRepresentable {
    let composition: AVComposition
    let rate: Float
    let seed: String

    func makeNSView(context: Context) -> ReelNSView {
        let view = ReelNSView()
        view.play(composition, rate: rate, seed: seed)
        return view
    }

    func updateNSView(_ view: ReelNSView, context: Context) {
        view.setRate(rate)
    }

    static func dismantleNSView(_ view: ReelNSView, coordinator: ()) {
        view.stop()
    }
}

final class ReelNSView: NSView {
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private var rate: Float = 1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let playerLayer = AVPlayerLayer(player: player)
        playerLayer.videoGravity = .resizeAspectFill
        layer = playerLayer
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func play(_ composition: AVComposition, rate: Float, seed: String) {
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: composition))
        let clips = max(1, Int(composition.duration.seconds / PreviewReel.clipLength))
        let start = Double(abs(seed.hashValue) % clips) * PreviewReel.clipLength
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        self.rate = rate
        player.rate = rate
    }

    func setRate(_ newRate: Float) {
        guard newRate != rate else { return }
        rate = newRate
        player.rate = newRate
    }

    func stop() {
        looper?.disableLooping()
        looper = nil
        player.pause()
        player.removeAllItems()
    }
}

/// Frame, or a stable gradient for audio-only mixes and frames still loading.
struct Artwork: View {
    let image: NSImage?
    let seed: String

    var body: some View {
        if let image {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
            // Stable across launches (`hashValue` is randomized per process): FNV-1a.
            let hash = seed.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
            let hue = Double(hash % 360) / 360
            LinearGradient(colors: [Color(hue: hue, saturation: 0.55, brightness: 0.45),
                                    Color(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.25)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(Image(systemName: "waveform").font(.largeTitle).foregroundStyle(.white.opacity(0.35)))
        }
    }
}

// MARK: - Moments

private struct MomentsView: View {
    @EnvironmentObject private var library: MacLibrary
    @ObservedObject private var bookmarks = BookmarkManager.shared
    let search: String

    /// One pass over all moments. Computed once per render (it used to run three times, each
    /// re-filtering every bookmark per mix).
    private func makeGroups() -> [(mix: MacMix, moments: [VideoBookmark])] {
        var byMix: [String: (mix: MacMix, moments: [VideoBookmark])] = [:]
        var unresolved = Set<String>()
        for moment in bookmarks.bookmarks where !unresolved.contains(moment.videoIdentifier) {
            // iPhone audio_catalog: IDs and Mac catalog: IDs may refer to one known server mix.
            guard let mix = library.mix(withID: moment.videoIdentifier) else {
                unresolved.insert(moment.videoIdentifier)
                continue
            }
            byMix[mix.id, default: (mix, [])].moments.append(moment)
        }
        return byMix.values
            .compactMap { group -> (mix: MacMix, moments: [VideoBookmark])? in
                // Search matches the mix (all its moments) or individual moment names.
                if search.isEmpty || group.mix.title.localizedCaseInsensitiveContains(search) { return group }
                let named = group.moments.filter { bookmarks.name(for: $0)?.localizedCaseInsensitiveContains(search) == true }
                return named.isEmpty ? nil : (group.mix, named)
            }
            .map { group in
                // Same order and one-heart-per-second rule as BookmarkManager.bookmarks(for:).
                var seconds = Set<Double>()
                let moments = group.moments.sorted {
                    if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
                    if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                    return $0.id.uuidString < $1.id.uuidString
                }.filter { seconds.insert(round($0.timestamp)).inserted }
                return (group.mix, moments)
            }
            .sorted { ($0.moments.map(\.createdAt).max() ?? .distantPast) > ($1.moments.map(\.createdAt).max() ?? .distantPast) }
    }

    var body: some View {
        let groups = makeGroups()
        Group {
            if groups.isEmpty {
                ContentUnavailableView("No moments yet", systemImage: "heart",
                                       description: Text("While a mix plays, press M or the heart to save the moment."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 28) {
                        ForEach(groups, id: \.mix.id) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(group.mix.title).font(.title3.weight(.semibold))
                                    Text("\(group.moments.count) moments · \(formatClock(group.mix.duration))")
                                        .foregroundStyle(.secondary)
                                }
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 14) {
                                        ForEach(group.moments) { MomentCard(mix: group.mix, moment: $0, width: 220) }
                                    }
                                }
                            }
                        }
                    }
                    .padding(24)
                }
            }
        }
        .navigationTitle("Moments")
        .navigationSubtitle(groups.isEmpty ? "" : "\(bookmarks.bookmarks.count) saved")
    }
}

struct MomentCard: View {
    @EnvironmentObject private var library: MacLibrary
    @EnvironmentObject private var player: MacPlayer
    let mix: MacMix
    let moment: VideoBookmark
    var width: CGFloat = 200
    var isCurrent = false
    @State private var image: NSImage?

    var body: some View {
        Button { Task { await player.open(mix, at: moment.timestamp, library: library) } } label: {
        VStack(alignment: .leading, spacing: 5) {
            Color.clear
                .frame(width: width, height: width * 9 / 16)
                .overlay { Artwork(image: image, seed: mix.id) }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(isCurrent ? Color.pink : .clear, lineWidth: 3)
                }
            Label(formatClock(moment.timestamp), systemImage: "heart.fill")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(isCurrent ? .pink : .secondary)
            if let name = BookmarkManager.shared.name(for: moment) {
                Text(name).font(.caption.weight(.semibold)).lineLimit(1)
                    .frame(width: width, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Moment at \(formatClock(moment.timestamp)) in \(mix.title)")
        .contextMenu {
            Button("Play from Here") { Task { await player.open(mix, at: moment.timestamp, library: library) } }
            Button("Delete Moment", role: .destructive) { BookmarkManager.shared.removeBookmark(moment) }
        }
        .task(id: moment.id) {
            image = await library.thumbnail(for: mix, at: moment.timestamp, maxSize: CGSize(width: width * 2, height: width * 9 / 8))
        }
    }
}

func formatHours(_ seconds: TimeInterval) -> String {
    let hours = seconds / 3600
    return hours >= 1 ? String(format: "%.1f hours", hours) : "\(Int(seconds / 60)) min"
}

/// Bottom bar while a mix keeps playing and you browse (like Apple Music's mini player).
struct MacNowPlayingBar: View {
    @EnvironmentObject private var player: MacPlayer
    @EnvironmentObject private var library: MacLibrary
    @State private var image: NSImage?

    var body: some View {
        if let mix = player.mix {
            HStack(spacing: 14) {
                Button { player.isMinimized = false } label: {
                    HStack(spacing: 12) {
                        Color.clear.frame(width: 64, height: 36)
                            .overlay { Artwork(image: image, seed: mix.id) }
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mix.title).font(.headline).lineLimit(1)
                            HStack(spacing: 6) {
                                if let moment = player.currentMoment {
                                    Label(moment, systemImage: "music.note").foregroundStyle(.pink).lineLimit(1)
                                }
                                MacBarClock(clock: player.clock, duration: player.duration)
                                    .fixedSize()
                                    .layoutPriority(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show the player")
                if let upNext = player.upNext {
                    // The mix ended while you browse: what's next, with a way to stop it.
                    HStack(spacing: 6) {
                        Text("Up next in").foregroundStyle(.secondary)
                        Text(timerInterval: Date()...max(upNext.startsAt, Date()), countsDown: true).monospacedDigit()
                        Text(upNext.mix.title).lineLimit(1).frame(maxWidth: 180, alignment: .leading)
                        Button("Play Now") { player.playUpNext() }.controlSize(.small)
                        Button("Cancel") { player.cancelUpNext() }.controlSize(.small)
                    }
                    .font(.caption)
                }
                Button { player.toggleMoment() } label: {
                    Image(systemName: player.isOnMoment ? "heart.fill" : "heart")
                        .foregroundStyle(player.isOnMoment ? .pink : .primary)
                }
                .buttonStyle(.plain)
                .help("Save moment")
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 28)
                }
                .buttonStyle(.plain)
                .help(player.isPlaying ? "Pause" : "Play")
                Button { player.isMinimized = false } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.plain)
                .help("Show the player")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial)
            .overlay(alignment: .top) { Divider() }
            .task(id: mix.id) { image = await library.thumbnail(for: mix) }
        }
    }
}

/// Elapsed / total, observing only the clock.
private struct MacBarClock: View {
    @ObservedObject var clock: PlaybackClock
    let duration: TimeInterval

    var body: some View {
        Text("\(formatClock(clock.time)) / \(formatClock(duration))")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}
