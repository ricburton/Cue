import AVKit
import SwiftUI

struct MixCover: View {
    let mix: Mix
    var large = false

    var body: some View {
        ZStack {
            let hue = Double(Int(mix.sha256.prefix(2), radix: 16) ?? 30) / 255
            RoundedRectangle(cornerRadius: 6).fill(Color(hue: hue, saturation: 0.38, brightness: 0.34))
            Canvas { context, size in
                let width = min(size.width, size.height)
                for fraction in [0.86, 0.77, 0.70, 0.56, 0.49] {
                    let side = width * fraction
                    let rect = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
                    context.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.24)), lineWidth: max(1, width / 180))
                }
                let side = width * 0.25
                context.fill(Path(ellipseIn: CGRect(x: (size.width-side)/2, y: (size.height-side)/2, width: side, height: side)), with: .color(.orange.opacity(0.9)))
            }
            if let url = mix.artworkURL, url.scheme == "https", (url.host?.hasSuffix(".sndcdn.com") == true || url.host == "cue-media.ricburton.com") {
                let artwork = large ? URL(string: url.absoluteString.replacingOccurrences(of: "-large.", with: "-t500x500.")) ?? url : url
                AsyncImage(url: artwork) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else if phase.error != nil && large {
                        AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                    }
                }
            } else if mix.isVideo, let url = mix.artworkURL, url.scheme == "https", url.host == musicHost {
                VideoCover(id: mix.id, url: url)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: large ? 20 : 8))
        .accessibilityHidden(true)
    }
}

private struct VideoCover: View {
    let id: String
    let url: URL
    @State private var cover: UIImage?

    var body: some View {
        Group {
            if let cover { Image(uiImage: cover).resizable().scaledToFill() }
            else { Color.clear }
        }
        .task(id: id) {
            cover = nil
            let file = URL.cachesDirectory.appendingPathComponent("cue-cover-" + id + ".jpg")
            if let cached = UIImage(contentsOfFile: file.path) {
                cover = cached
                return
            }
            let request = URLRequest(url: url)
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled,
                  let image = UIImage(data: data) else { return }
            cover = image
            try? data.write(to: file, options: .atomic)
        }
    }
}

struct OfflineLibraryView: View {
    @ObservedObject private var model = LibraryDownloads.shared
    @ObservedObject private var collection = LibraryCollection.shared
    @Binding var expanded: Bool
    let videoRequest: Int
    let isActive: Bool
    @Environment(\.scenePhase) private var phase
    @StateObject private var preview = MixPreview()
    @AppStorage("MusicScrollVideoPreviews") private var scrollMode = true
    @State private var onScreen = Set<String>()
    @State private var showingPhotos = false
    @State private var minimum = 0
    @State private var appeared = false
    @State private var handledVideoRequest = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var scope = Scope.all
    @State private var showPlaylists = false
    @State private var showTransfers = false
    @State private var addToPlaylist: Mix?
    @State private var pendingPlay: (mix: Mix, queue: [Mix])?

    private enum Scope: String, CaseIterable {
        case all = "All", favorites = "Favorites", offline = "Offline", videos = "Videos"
    }

    private var visible: [Mix] {
        let result = model.items.filter { mix in
            switch scope {
            case .favorites where !collection.favorites.contains(mix.id): return false
            case .offline where !model.saved.contains(mix.id): return false
            case .videos where !mix.isVideo || (mix.duration ?? 0) < Double(minimum): return false
            default: break
            }
            return search.isEmpty || mix.title.localizedStandardContains(search) || mix.artist?.localizedStandardContains(search) == true
        }
        return scope == .videos ? result.sorted { ($0.duration ?? 0) > ($1.duration ?? 0) } : result
    }

    private var previewID: String? {
        guard scope == .videos, scrollMode, !reduceMotion, isActive, appeared, !expanded, phase == .active,
              !showingPhotos, !showTransfers, !showPlaylists, addToPlaylist == nil else { return nil }
        return visible.first { onScreen.contains($0.id) }?.id
    }

    private var recentMixes: [Mix] {
        let lookup = Dictionary(model.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return collection.recent.compactMap { lookup[$0] }.filter { $0.savedPosition > 0 }.prefix(8).map { $0 }
    }

    private func play(_ mix: Mix, in queue: [Mix]) {
        let playback = LibraryPlayer.shared
        if mix.id != playback.mix?.id { playback.open(mix, in: queue) }
        else { playback.updateQueue(queue); if !playback.playing && !playback.loading { playback.resume() } }
        expanded = true
    }

    var body: some View {
        NavigationStack {
            List {
                if let message = model.message {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(message).font(.callout).foregroundStyle(.secondary)
                        Button("Refresh music") { Task { await model.refresh() } }
                    }
                }
                if scope == .all && search.isEmpty {
                    Section {
                        Button { scope = .videos } label: {
                            HStack {
                                Label("Video mixes", systemImage: "play.rectangle.fill").font(.headline)
                                Spacer()
                                Text(model.items.filter(\.isVideo).count, format: .number).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                            }
                        }.accessibilityLabel("Video mixes")
                    }
                }
                if search.isEmpty && scope == .all {
                    let recent = recentMixes
                    if !recent.isEmpty {
                        Section {
                            ContinueListening(mixes: recent) { mix in play(mix, in: model.items) }
                                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                        }
                    }
                }
                Section {
                    Picker("Filter library", selection: $scope) {
                        ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                let matches = visible
                Section {
                    if scope == .videos {
                        HStack {
                            Button("Photos & iCloud", systemImage: "photo.on.rectangle.angled") { showingPhotos = true }
                            Spacer()
                            Menu {
                                Picker("Duration", selection: $minimum) {
                                    Text("All lengths").tag(0)
                                    Text("10 min+").tag(600)
                                    Text("30 min+").tag(1800)
                                    Text("2 hours+").tag(7200)
                                }
                            } label: {
                                Label(minimum == 0 ? "All lengths" : minimum == 7200 ? "2 hours+" : "\(minimum / 60) min+",
                                      systemImage: "line.3.horizontal.decrease.circle")
                            }
                        }.buttonStyle(.borderless).font(.subheadline)
                    }
                    ForEach(matches) { mix in
                        if scope == .videos && scrollMode {
                            VideoMixCard(mix: mix, preview: preview, saved: model.saved.contains(mix.id),
                                         pending: model.pending.contains(mix.id), favorite: collection.favorites.contains(mix.id),
                                         play: { play(mix, in: matches) }, add: { addToPlaylist = mix })
                                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                                .listRowSeparator(.hidden).listRowBackground(Color.clear)
                                .onScrollVisibilityChange(threshold: 0.65) { visible in
                                    if visible { onScreen.insert(mix.id) }
                                    else { onScreen.remove(mix.id) }
                                }
                                .onDisappear { onScreen.remove(mix.id) }
                        } else {
                            LibraryMixRow(mix: mix, saved: model.saved.contains(mix.id), pending: model.pending.contains(mix.id),
                                          favorite: collection.favorites.contains(mix.id), play: { play(mix, in: matches) },
                                          add: { addToPlaylist = mix })
                        }
                    }
                    if matches.isEmpty {
                        if (!model.ready || model.refreshing) && model.items.isEmpty { ProgressView("Opening library") }
                        else if !search.isEmpty { ContentUnavailableView.search(text: search) }
                        else if scope == .favorites {
                            ContentUnavailableView("No favorites yet", systemImage: "heart",
                                description: Text("Tap the heart on a mix to save it here."))
                        } else if scope == .offline {
                            ContentUnavailableView("No downloads yet", systemImage: "arrow.down.circle",
                                description: Text("Tap a download arrow to listen offline."))
                        } else if scope == .videos && minimum != 0 {
                            Button("Show videos of all lengths") { minimum = 0 }
                        } else { ContentUnavailableView("No mixes available", systemImage: "music.note.list") }
                    }
                } header: {
                    HStack {
                        Text("\(matches.count) mixes")
                        Spacer()
                        if !model.pending.isEmpty {
                            Button("\(model.pending.count) downloading") { showTransfers = true }
                        }
                    }
                }
            }
            .id(videoRequest)
            .listSectionSpacing(16)
            .navigationTitle(scope == .videos ? "Video mixes" : "Music")
            .navigationDestination(isPresented: $showingPhotos) { VideoPlayerView(showAllVideosOnOpen: true) }
            .onAppear { appeared = true }
            .onDisappear { appeared = false; preview.stop() }
            .onChange(of: videoRequest, initial: true) { _, newValue in
                guard newValue != handledVideoRequest else { return }
                handledVideoRequest = newValue
                showingPhotos = false
                search = ""
                scope = .videos
                minimum = 0
            }
            .onChange(of: scope) { _, _ in minimum = 0 }
            .onChange(of: previewID, initial: true) { _, id in
                preview.select(model.items.first { $0.id == id })
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if scope == .videos {
                        Button(scrollMode ? "List mode" : "Scroll mode", systemImage: scrollMode ? "list.bullet" : "play.rectangle.fill") {
                            scrollMode.toggle()
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Playlists", systemImage: "music.note.list") { showPlaylists = true }
                    Button("Manage downloads", systemImage: model.pending.isEmpty ? "arrow.down.circle" : "arrow.down.circle.fill") {
                        showTransfers = true
                    }
                }
            }
            .searchable(text: $search, prompt: "Mix or artist")
            .safeAreaInset(edge: .bottom, spacing: 0) { LibraryMiniPlayer(expanded: $expanded) }
            .refreshable { await model.refresh() }
            .onChange(of: phase) { _, next in
                if next == .active && !model.refreshing { Task { await model.refresh() } }
            }
            .task {
                LibraryPlayer.shared.restore(from: model.items)
                await model.refresh()
                LibraryPlayer.shared.restore(from: model.items)
            }
            .sheet(isPresented: $expanded) { MixPlayerSheet(playback: .shared) }
            .sheet(isPresented: $showTransfers) { DownloadCenter() }
            .sheet(item: $addToPlaylist) { PlaylistManager(adding: $0) }
            .sheet(isPresented: $showPlaylists, onDismiss: {
                if let pendingPlay {
                    play(pendingPlay.mix, in: pendingPlay.queue)
                    self.pendingPlay = nil
                }
            }) {
                PlaylistManager(adding: nil) { mix, list in
                    pendingPlay = (mix, list)
                    showPlaylists = false
                }
            }
        }
    }
}

private struct ContinueListening: View {
    let mixes: [Mix]
    let play: (Mix) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Continue listening").font(.title3.bold()).padding(.leading, 8).padding(.top, 6)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 14) {
                    ForEach(mixes) { mix in
                        Button { play(mix) } label: {
                            HStack(spacing: 12) {
                                MixCover(mix: mix).frame(width: 84, height: 84)
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(mix.title).font(.subheadline.bold()).lineLimit(2)
                                    Text(Duration.seconds(mix.savedPosition).formatted(.time(pattern: .hourMinuteSecond)))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    ProgressView(value: min(mix.savedPosition / max(mix.duration ?? mix.savedPosition, 1), 1))
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(12).frame(width: 288, alignment: .leading)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                        }.buttonStyle(.plain).accessibilityLabel("Resume " + mix.title)
                    }
                }
            }.scrollIndicators(.hidden)
        }.padding(.vertical, 3)
    }
}

private struct LibraryMixRow: View {
    let mix: Mix
    let saved: Bool
    let pending: Bool
    let favorite: Bool
    let play: () -> Void
    let add: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: play) {
                HStack(spacing: 12) {
                    MixCover(mix: mix).frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(mix.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        HStack(spacing: 4) {
                            if favorite { Image(systemName: "heart.fill").foregroundStyle(.tint) }
                            Text(mix.detail).lineLimit(1)
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(mix.title)
            DownloadButton(mix: mix, saved: saved, pending: pending)
        }
        .contextMenu {
            Button(favorite ? "Remove from favorites" : "Add to favorites", systemImage: favorite ? "heart.slash" : "heart") {
                LibraryCollection.shared.toggleFavorite(mix)
            }
            Button("Add to playlist", systemImage: "text.badge.plus", action: add)
        }
        .swipeActions(edge: .leading) {
            Button(favorite ? "Unfavorite" : "Favorite", systemImage: favorite ? "heart.slash" : "heart.fill") {
                LibraryCollection.shared.toggleFavorite(mix)
            }.tint(.pink)
        }
        .swipeActions(edge: .trailing) {
            Button("Playlist", systemImage: "text.badge.plus", action: add).tint(.accentColor)
        }
    }
}

private struct LibraryMiniPlayer: View {
    @ObservedObject private var playback = LibraryPlayer.shared
    @Binding var expanded: Bool

    var body: some View {
        if let mix = playback.mix {
            HStack(spacing: 6) {
                Button { expanded = true } label: {
                    HStack(spacing: 10) {
                        MixCover(mix: mix).frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mix.title).lineLimit(1).font(.subheadline.bold())
                            if let problem = playback.problem {
                                Text(problem).lineLimit(1).foregroundStyle(.secondary).font(.caption)
                            } else {
                                Text(Duration.seconds(playback.elapsed).formatted(.time(pattern: .hourMinuteSecond)))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Open player for " + mix.title)
                Button { playback.toggle() } label: {
                    Image(systemName: playback.playing || playback.loading ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
                }.accessibilityLabel(playback.playing || playback.loading ? "Pause" : "Play")
                Button { playback.step(1) } label: { Image(systemName: "forward.end.fill").frame(width: 44, height: 44) }
                    .disabled(!playback.hasNext).accessibilityLabel("Next mix")
            }.padding(.horizontal, 16).padding(.vertical, 7).background(.regularMaterial)
        }
    }
}

private struct MixPlayerSheet: View {
    @ObservedObject var playback: LibraryPlayer
    @ObservedObject private var collection = LibraryCollection.shared
    @ObservedObject private var downloads = LibraryDownloads.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var scrub: Double?
    @State private var adding: Mix?
    private let gold = Color(red: 1, green: 0.76, blue: 0.4)

    var body: some View {
        NavigationStack {
            ScrollView {
                if let mix = playback.mix {
                    VStack(spacing: 22) {
                        if mix.isVideo {
                            LibraryVideoSurface(player: playback.player)
                                .aspectRatio(16 / 9, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 16))
                        } else {
                            MixCover(mix: mix, large: true).frame(maxWidth: 310)
                                .shadow(color: .black.opacity(0.38), radius: 22, y: 10)
                        }
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(mix.title).font(.title3.bold()).lineLimit(4)
                                if let artist = mix.artist { Text(artist).font(.subheadline).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            let favorite = collection.favorites.contains(mix.id)
                            Button { collection.toggleFavorite(mix) } label: {
                                Image(systemName: favorite ? "heart.fill" : "heart").font(.title2).frame(width: 44,height: 44)
                            }.accessibilityLabel(favorite ? "Remove from favorites" : "Add to favorites")
                        }
                        if let problem = playback.problem {
                            recovery(for: mix, message: problem)
                        } else if playback.waitingForMedia {
                            recovery(for: mix, message: "This mix is taking longer to load.")
                        } else if playback.loading { ProgressView("Loading mix") }
                        timeline
                        transport
                        tools(for: mix)
                        if let deadline = playback.sleepDeadline {
                            HStack {
                                Image(systemName: "moon.fill")
                                Text("Pausing in")
                                Text(deadline, style: .timer).monospacedDigit().fixedSize()
                            }.font(.footnote).foregroundStyle(gold)
                        } else if playback.stopAfterMix {
                            Text("Stopping after this mix").font(.footnote).foregroundStyle(gold)
                        }
                    }.frame(maxWidth: 620).padding(24).frame(maxWidth: .infinity)
                }
            }
            .background {
                ZStack {
                    Color(white: 0.065)
                    if let mix = playback.mix {
                        MixCover(mix: mix).scaleEffect(1.65).blur(radius: 75).opacity(0.26)
                        LinearGradient(colors: [.clear, Color(white: 0.055)], startPoint: .top, endPoint: .bottom)
                    }
                }.ignoresSafeArea()
            }
            .navigationTitle("Now playing").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .onChange(of: playback.mix?.id) { scrub = nil }
            .sheet(item: $adding) { PlaylistManager(adding: $0) }
        }.preferredColorScheme(.dark).tint(gold).presentationDragIndicator(.visible)
    }

    private func recovery(for mix: Mix, message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: "exclamationmark.circle")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Button("Retry playback", systemImage: "arrow.clockwise", action: playback.retry)
            if let source = mix.originalPlaybackSource {
                Button("Open in \(source.name)", systemImage: "arrow.up.right.square") {
                    playback.pause()
                    openURL(source.url)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var timeline: some View {
        VStack(spacing: 0) {
            Slider(value: Binding(get: { min(scrub ?? playback.elapsed, max(playback.duration, 1)) }, set: { scrub = $0 }),
                   in: 0...max(playback.duration, 1), onEditingChanged: { editing in
                if !editing, let scrub { playback.seek(scrub); self.scrub = nil }
            }).disabled(playback.duration <= 0).accessibilityLabel("Playback position")
            HStack {
                Text(Duration.seconds(scrub ?? playback.elapsed).formatted(.time(pattern: .hourMinuteSecond)))
                Spacer()
                Text(Duration.seconds(playback.duration).formatted(.time(pattern: .hourMinuteSecond)))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private var transport: some View {
        HStack(spacing: 0) {
            Button { playback.step(-1) } label: { Image(systemName: "backward.end.fill").frame(width: 44,height: 44) }
                .disabled(!playback.hasPrevious).accessibilityLabel("Previous mix")
            Spacer(minLength: 0)
            Button { playback.seek(playback.elapsed - 30) } label: { Image(systemName: "gobackward.30").frame(width: 44,height: 44) }
                .accessibilityLabel("Back 30 seconds")
            Spacer(minLength: 0)
            Button { playback.toggle() } label: {
                Image(systemName: playback.playing || playback.loading ? "pause.fill" : "play.fill")
                    .foregroundStyle(.black).frame(width: 68,height: 68).background(gold, in: Circle())
            }.accessibilityLabel(playback.playing || playback.loading ? "Pause" : "Play")
            Spacer(minLength: 0)
            Button { playback.seek(playback.elapsed + 30) } label: { Image(systemName: "goforward.30").frame(width: 44,height: 44) }
                .accessibilityLabel("Forward 30 seconds")
            Spacer(minLength: 0)
            Button { playback.step(1) } label: { Image(systemName: "forward.end.fill").frame(width: 44,height: 44) }
                .disabled(!playback.hasNext).accessibilityLabel("Next mix")
        }.font(.title2).tint(.white)
    }

    private func tools(for mix: Mix) -> some View {
        HStack {
            DownloadButton(mix: mix, saved: downloads.saved.contains(mix.id), pending: downloads.pending.contains(mix.id))
            Spacer()
            Button { adding = mix } label: { Image(systemName: "text.badge.plus").frame(width: 44, height: 44) }
                .accessibilityLabel("Add to playlist")
            Spacer()
            Menu {
                ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                    Button("\(rate.formatted())×") { playback.setSpeed(Float(rate)) }
                }
            } label: { Text("\(playback.speed.formatted())×").font(.body.bold()).frame(minWidth: 44, minHeight: 44) }
            .accessibilityLabel("Playback speed")
            Spacer()
            Menu {
                ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                    Button("\(minutes) minutes") { playback.sleep(inMinutes: minutes) }
                }
                Button("End of this mix") { playback.sleep(inMinutes: nil) }
                if playback.sleepDeadline != nil || playback.stopAfterMix {
                    Button("Cancel sleep timer", role: .destructive) { playback.cancelSleep() }
                }
            } label: {
                Image(systemName: playback.sleepDeadline != nil || playback.stopAfterMix ? "moon.fill" : "moon")
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Sleep timer")
        }.font(.title3)
    }
}

struct LibraryVideoSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    let player: AVPlayer
    func makeUIView(context: Context) -> Surface { let surface = Surface(); surface.backgroundColor = .black; return surface }
    func updateUIView(_ uiView: Surface, context: Context) { (uiView.layer as? AVPlayerLayer)?.player = player }
}
