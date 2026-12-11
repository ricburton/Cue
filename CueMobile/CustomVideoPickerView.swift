import AVFoundation
import PhotosUI
import SwiftUI

private enum PhotoVideoSort: String, CaseIterable, Identifiable {
    case longest = "Longest first", shortest = "Shortest first", title = "Title A–Z"
    var id: Self { self }

    func precedes(_ lhs: VideoItem, _ rhs: VideoItem) -> Bool {
        if self != .title, lhs.duration != rhs.duration {
            return self == .longest ? lhs.duration > rhs.duration : lhs.duration < rhs.duration
        }
        let comparison = lhs.name.localizedStandardCompare(rhs.name)
        return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
    }
}

struct PhotoVideoLibraryView: View {
    @ObservedObject var library: VideoPlayerViewModel
    let play: (VideoItem, [VideoItem]) -> Void
    let previewsEnabled: Bool
    @AppStorage("photoVideoAutoplayGrid") private var useGrid = true
    @State private var activePreviewIDs: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("photoVideoSort") private var sort: PhotoVideoSort = .longest
    @State private var query = ""
    @State private var pendingRemoval: VideoItem?
    @State private var storageMessage: String?
    @AppStorage("photoVideoDurationFilter") private var savedDuration: VideoDurationFilter = .all
    @State private var entryDuration: VideoDurationFilter?
    @State private var showLimitedPicker = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    init(library: VideoPlayerViewModel, showAllVideosOnOpen: Bool = false, previewsEnabled: Bool = true, play: @escaping (VideoItem, [VideoItem]) -> Void) {
        self.library = library
        self.previewsEnabled = previewsEnabled
        self.play = play
        _entryDuration = State(initialValue: showAllVideosOnOpen ? .all : nil)
    }

    private var filter: VideoDurationFilter { entryDuration ?? savedDuration }
    private var durationSelection: Binding<VideoDurationFilter> {
        Binding(get: { filter }, set: { value in
            if entryDuration != nil { entryDuration = value } else { savedDuration = value }
        })
    }

    var body: some View {
        Group {
            if useGrid {
                let savedIDs = Set(library.saved.map(\.id))
                let photos = library.photos.filter { filter.includes($0.duration) && matchesQuery($0) }
                let saved = library.saved.filter { filter.includes($0.duration) && matchesQuery($0) }
                let videos = (saved + photos.filter { !savedIDs.contains($0.id) }).sorted(by: sort.precedes)
                gridBrowser(videos: videos, count: photos.count)
            } else {
                let copies = Dictionary(library.saved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let matches = display(library.photos.filter { filter.includes($0.duration) }).map { copies[$0.id] ?? $0 }
                listBrowser(saved: display(library.saved), previous: display(library.previousSelections), matches: matches)
            }
        }
        .navigationTitle("Photos")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search videos")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { useGrid.toggle() } label: {
                    Label(useGrid ? "Show list" : "Show autoplay grid", systemImage: useGrid ? "list.bullet" : "square.grid.2x2")
                }
                .accessibilityIdentifier("photo.layout")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort videos", selection: $sort) {
                        ForEach(PhotoVideoSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Label("Sort videos", systemImage: "arrow.up.arrow.down")
                }
                .accessibilityLabel("Sort videos")
                .accessibilityValue(sort.rawValue)
            }
        }
        .alert("Remove download?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), presenting: pendingRemoval) { video in
            Button("Remove download", role: .destructive) {
                do {
                    let bytes = try library.removeDownload(video)
                    storageMessage = "Removed \(bytes.formatted(.byteCount(style: .file))) of downloads."
                } catch {
                    storageMessage = "Couldn’t remove the download. \(error.localizedDescription)"
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { video in
            Text("Remove the \((video.downloadedBytes ?? 0).formatted(.byteCount(style: .file))) copy of “\(video.name)” stored by Cue? Your Photos library is unaffected.")
        }
        .background(LimitedPhotoPicker(present: $showLimitedPicker))
        .task { library.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { library.refresh() }
        }
    }

    @ViewBuilder private func libraryControls(count: Int) -> some View {
        if library.hasAccess {
            Picker("Video duration", selection: durationSelection) {
                ForEach(VideoDurationFilter.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("photo.duration")
            if !library.loading {
                Text("\(count) of \(library.photos.count) Photos videos")
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("photo.matchCount")
            }
        }
        if library.access == .limited {
            Text("Cue can see the videos you selected. Choose more videos or allow full Photos access in Settings.")
                .font(.footnote)
            Button("Manage selected photos and videos") { showLimitedPicker = true }
            settingsButton
        } else if !library.hasAccess {
            accessPrompt
        }
    }

    private func listBrowser(saved: [VideoItem], previous: [VideoItem], matches: [VideoItem]) -> some View {
        List {
            Section("Photos access") { libraryControls(count: matches.count) }
            if let error = library.storageError { Text(error).foregroundStyle(.red) }
            if !library.saved.isEmpty || storageMessage != nil {
                Section {
                    if saved.isEmpty, !library.saved.isEmpty {
                        Text("No downloads match “\(searchTerm)”.").foregroundStyle(.secondary)
                    }
                    ForEach(saved) { video in row(video, queue: saved) }
                } header: {
                    Text("On this iPhone")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(library.savedBytes.formatted(.byteCount(style: .file))) in downloads")
                            .accessibilityIdentifier("photo.storageUsage")
                        if let storageMessage {
                            Text(storageMessage).accessibilityIdentifier("photo.storageMessage")
                        }
                    }
                }
            }
            if !previous.isEmpty || (library.hasAccess && !library.loading && library.unavailableSelectionCount > 0) {
                Section("Your selections") {
                    ForEach(previous) { video in row(video, queue: previous) }
                    if !library.loading, library.unavailableSelectionCount > 0 {
                        Text("\(library.unavailableSelectionCount) of your earlier selections are unavailable in this Photos library. Check Photos access and your iCloud account.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if library.hasAccess {
                Section("Photos library") {
                    if library.loading {
                        ProgressView("Finding videos…")
                    } else if matches.isEmpty {
                        if !searchTerm.isEmpty {
                            Text("No Photos videos match “\(searchTerm)” with this filter.").foregroundStyle(.secondary)
                        } else if filter != .all {
                            Button("Show all durations") { durationSelection.wrappedValue = .all }
                        } else {
                            Text("No videos are visible in this Photos library.").foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(matches) { video in row(video, queue: matches) }
                    }
                }
            }
            Section { cloudHelp }
        }
        .listStyle(.insetGrouped)
    }

    private var cloudHelp: some View {
        DisclosureGroup("Missing an iCloud video?") {
            Text("Check that this iPhone uses the Apple Account containing the video. In Settings, tap your name, then iCloud, Photos, and Sync this iPhone.")
                .font(.footnote)
            Link("Apple’s guide to missing videos", destination: URL(string: "https://support.apple.com/118558")!)
        }
    }

    private func gridBrowser(videos: [VideoItem], count: Int) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                libraryControls(count: count)
                if let error = library.storageError { Text(error).foregroundStyle(.red) }
                if !library.saved.isEmpty {
                    Text("\(library.savedBytes.formatted(.byteCount(style: .file))) in downloads")
                        .font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("photo.storageUsage")
                }
                if let storageMessage { Text(storageMessage).font(.footnote).accessibilityIdentifier("photo.storageMessage") }
                if library.hasAccess, !library.loading, library.unavailableSelectionCount > 0 {
                    Text("\(library.unavailableSelectionCount) of your earlier selections are unavailable in this Photos library. Check Photos access and your iCloud account.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                cloudHelp
                if library.loading && videos.isEmpty {
                    ProgressView("Finding videos…")
                } else if videos.isEmpty && library.hasAccess {
                    Text(searchTerm.isEmpty ? "No videos at this duration." : "No videos match “\(searchTerm)”.")
                        .foregroundStyle(.secondary)
                    if filter != .all { Button("Show all durations") { durationSelection.wrappedValue = .all } }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 280), spacing: 12)], alignment: .leading, spacing: 16) {
                    ForEach(videos) { video in
                        VStack(alignment: .leading, spacing: 5) {
                            Button { play(video, videos) } label: {
                                ZStack(alignment: .bottomTrailing) {
                                    Color.clear.aspectRatio(16.0 / 10.0, contentMode: .fit)
                                        .overlay {
                                            PhotoGridArtwork(video: video, autoplay: previewsEnabled && !reduceMotion && scenePhase == .active && activePreviewIDs.contains(video.id))
                                        }
                                        .clipped()
                                    Text(Duration.seconds(video.duration).formatted(.time(pattern: .hourMinuteSecond)))
                                        .font(.caption2.monospacedDigit().weight(.semibold))
                                        .padding(.horizontal, 5).padding(.vertical, 3)
                                        .foregroundStyle(.white).background(.black.opacity(0.65), in: Capsule())
                                        .padding(6)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Play \(video.name)")
                            HStack(spacing: 5) {
                                Text(video.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                downloadControl(video)
                            }
                            transferStatus(video)
                        }
                        .id(video.id)
                    }
                }
                .scrollTargetLayout()
            }
            .padding()
        }
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.55) { ids in
            activePreviewIDs = Set(ids.prefix(4))
        }
        .onDisappear { activePreviewIDs = [] }
    }

    private var searchTerm: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func matchesQuery(_ item: VideoItem) -> Bool {
        searchTerm.isEmpty || item.name.localizedStandardContains(searchTerm)
    }

    private func display(_ items: [VideoItem]) -> [VideoItem] {
        items.filter { matchesQuery($0) }.sorted(by: sort.precedes)
    }

    @ViewBuilder private var accessPrompt: some View {
        switch library.access {
        case .notDetermined:
            Text("Give Cue access to find videos stored in Photos and iCloud.").font(.footnote)
            Button("Choose Photos access") { Task { await library.authorize() } }
        case .restricted:
            Text("Photos access is restricted on this iPhone.").foregroundStyle(.secondary)
        default:
            Text("Photos access is turned off for Cue.").font(.footnote)
            settingsButton
        }
    }

    private var settingsButton: some View {
        Button("Open Photos access settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
    }

    private func row(_ video: VideoItem, queue: [VideoItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { play(video, queue) } label: {
                    HStack(spacing: 12) {
                        PhotoVideoArtwork(video: video)
                            .frame(width: 64, height: 50)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(video.name).font(.headline).foregroundStyle(.primary).lineLimit(2)
                            HStack(spacing: 6) {
                                Text(Duration.seconds(video.duration).formatted(.time(pattern: .hourMinuteSecond)))
                                if let bytes = video.downloadedBytes {
                                    Text("·")
                                    Text(bytes.formatted(.byteCount(style: .file)))
                                }
                            }
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Play \(video.name)")
                downloadControl(video)
            }
            transferStatus(video)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func downloadControl(_ video: VideoItem) -> some View {
        if let bytes = video.downloadedBytes {
            Button {
                pendingRemoval = video
            } label: {
                Image(systemName: "trash").font(.body)
                    .foregroundStyle(.secondary).frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove download of \(video.name)")
            .accessibilityValue(bytes.formatted(.byteCount(style: .file)))
        } else if library.progress[video.id] != nil {
            Button { library.cancel(video.id) } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Cancel download of \(video.name)")
        } else {
            Button {
                storageMessage = nil
                library.download(video)
            } label: {
                Image(systemName: "arrow.down.circle").font(.title2)
                    .frame(minWidth: 44, minHeight: 44)
            }.buttonStyle(.borderless)
                .accessibilityLabel("Download \(video.name)")
        }
    }

    @ViewBuilder private func transferStatus(_ video: VideoItem) -> some View {
        if let progress = library.progress[video.id] {
            if progress > 0 {
                ProgressView(value: progress) {
                    Text("Downloading \(progress.formatted(.percent.precision(.fractionLength(0))))")
                }.font(.caption.monospacedDigit())
            } else {
                ProgressView("Preparing download…").font(.caption)
            }
        }
        if let error = library.errors[video.id] {
            Text("Download failed. \(error)").font(.footnote).foregroundStyle(.red)
        }
    }

}

private struct PhotoGridArtwork: View {
    let video: VideoItem
    let autoplay: Bool
    @State private var localPreview: URL?
    @State private var request = PHInvalidImageRequestID
    @State private var generation: UUID?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                PhotoVideoArtwork(video: video, targetSize: CGSize(width: 420, height: 270))
                if autoplay, let localPreview { MutedVideoPreview(url: localPreview) }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .task(id: autoplay ? video.url : nil) {
            reset()
            guard autoplay else { return }
            if video.url.isFileURL { localPreview = video.url; return }
            if let cached = VideoPreviewCache.shared.getPreviewURL(for: video.id) { localPreview = cached; return }
            guard let asset = PhotoVideoAssets.asset(video.id) else { return }
            let token = UUID()
            generation = token
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .fastFormat
            request = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { @Sendable result, _, _ in
                guard let url = (result as? AVURLAsset)?.url, url.isFileURL else { return }
                Task { @MainActor in
                    guard generation == token else { return }
                    localPreview = url
                }
            }
        }
        .onDisappear { reset() }
    }

    private func reset() {
        generation = nil
        if request != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(request) }
        request = PHInvalidImageRequestID
        localPreview = nil
    }
}

private struct PhotoVideoArtwork: View {
    let video: VideoItem
    var targetSize = CGSize(width: 192, height: 150)
    @State private var image: UIImage?
    @State private var request: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        ZStack {
            Color.accentColor.opacity(0.12)
            Image(systemName: "film").foregroundStyle(Color.accentColor)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .accessibilityHidden(true)
        .task(id: video.url) {
            if video.url.isFileURL {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video.url))
                generator.maximumSize = targetSize
                generator.appliesPreferredTrackTransform = true
                if let frame = try? await generator.image(at: .zero), !Task.isCancelled {
                    image = UIImage(cgImage: frame.image)
                }
            } else if let asset = PhotoVideoAssets.asset(video.id) {
                let options = PHImageRequestOptions()
                options.isNetworkAccessAllowed = true
                options.resizeMode = .fast
                request = PHImageManager.default().requestImage(for: asset, targetSize: targetSize,
                                                                 contentMode: .aspectFill, options: options) { @Sendable thumbnail, _ in
                    if let thumbnail { Task { @MainActor in image = thumbnail } }
                }
            }
        }
        .onDisappear {
            PHImageManager.default().cancelImageRequest(request)
            request = PHInvalidImageRequestID
        }
    }
}

private struct LimitedPhotoPicker: UIViewControllerRepresentable {
    @Binding var present: Bool

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }
    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard present, controller.view.window != nil, controller.presentedViewController == nil else { return }
        DispatchQueue.main.async {
            guard present else { return }
            present = false
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller)
        }
    }
}
