import SwiftUI

struct AudioPlayerView: View {
    let onDismiss: () -> Void

    @ObservedObject private var playback = AudioPlaybackController.shared
    @ObservedObject private var bookmarks = BookmarkManager.shared
    @StateObject private var analyzer = AudioAnalyzer()
    @AppStorage("selectedVisualizerIndex") private var visualizerIndex = 0
    @AppStorage("audioShowsVisualizer") private var showsVisualizer = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showQueue = false
    @State private var scrubPosition: Double?
    private let amber = Color(red: 0.98, green: 0.74, blue: 0.38)

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    if let file = playback.currentFile {
                        if geometry.size.width > geometry.size.height {
                            HStack(alignment: .center, spacing: 28) {
                                artwork(file).frame(width: geometry.size.width * 0.32)
                                detail(file)
                            }
                            .padding(24)
                        } else {
                            VStack(spacing: 24) {
                                artwork(file).frame(maxWidth: min(geometry.size.width - 52, max(190, geometry.size.height * 0.43)))
                                detail(file)
                            }
                            .padding(.horizontal, 26)
                            .padding(.vertical, 14)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .background(LinearGradient(colors: [Color(red: 0.16, green: 0.15, blue: 0.14), Color(red: 0.055, green: 0.055, blue: 0.06)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea())
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close player", systemImage: "chevron.down", action: onDismiss)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Play queue", systemImage: "list.bullet") { showQueue = true }
                }
            }
            .sheet(isPresented: $showQueue) { queueView }
            .alert("Playback unavailable", isPresented: Binding(get: { playback.errorMessage != nil }, set: { if !$0 { playback.errorMessage = nil } })) {
                Button("OK") { playback.errorMessage = nil }
            } message: { Text(playback.errorMessage ?? "") }
            .onChange(of: playback.currentFile?.id) { _, _ in scrubPosition = nil }
            .onChange(of: playback.position) { _, _ in
                if showsVisualizer && playback.isPlaying && !reduceMotion { analyzer.update() }
            }
        }
        .preferredColorScheme(.dark)
        .tint(amber)
    }

    private func artwork(_ file: AudioFile) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if showsVisualizer {
                AudioVisualizerView(analyzer: analyzer, selectedIndex: $visualizerIndex)
                    .background(.black)
            } else {
                AudioCover(file: file)
            }
            Button {
                showsVisualizer.toggle()
            } label: {
                Image(systemName: showsVisualizer ? "opticaldisc" : "waveform")
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.6), in: Circle())
            }
            .accessibilityLabel(showsVisualizer ? "Show artwork" : "Show visualizer")
            .padding(8)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.3), radius: 15, y: 8)
    }

    private func detail(_ file: AudioFile) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(file.title).font(.title.bold()).fixedSize(horizontal: false, vertical: true)
                if let artist = file.artist { Text(artist).font(.headline).foregroundStyle(.secondary) }
            }
            VStack(spacing: 0) {
                let displayed = scrubPosition ?? playback.position
                Slider(value: Binding(get: { min(displayed, file.duration) }, set: { scrubPosition = $0 }),
                       in: 0...max(file.duration, 1)) { editing in
                    if !editing, let target = scrubPosition { playback.seek(to: target); scrubPosition = nil }
                }
                .accessibilityLabel("Playback position")
                .accessibilityValue(AudioPlayerView.clock(displayed))
                HStack {
                    Text(Self.clock(displayed))
                    Spacer()
                    Text("−" + Self.clock(max(0, file.duration - displayed)))
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack {
                transport("Previous track", "backward.end.fill", action: playback.previous).disabled(!playback.hasPrevious)
                Spacer()
                transport("Back 30 seconds", "gobackward.30") { playback.seek(to: playback.position - 30) }
                Spacer()
                Button(action: playback.toggle) {
                    Group {
                        if playback.isWaiting { ProgressView().tint(.black) }
                        else { Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").font(.title2.bold()) }
                    }
                    .frame(width: 64, height: 64).foregroundStyle(.black).background(amber, in: Circle())
                }
                .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                Spacer()
                transport("Forward 30 seconds", "goforward.30") { playback.seek(to: playback.position + 30) }
                Spacer()
                transport("Next track", "forward.end.fill", action: playback.next).disabled(!playback.hasNext)
            }
            Divider()
            bookmarkControls(file)
        }
        .frame(maxWidth: 520, alignment: .leading)
    }

    private func transport(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.title3).frame(minWidth: 44, minHeight: 44) }
            .accessibilityLabel(title)
            .tint(.primary)
    }

    @ViewBuilder private func bookmarkControls(_ file: AudioFile) -> some View {
        let id = "audio_\(file.id)"
        let marks = bookmarks.bookmarks(for: id)
        let marked = bookmarks.hasBookmark(videoIdentifier: id, timestamp: playback.position)
        HStack {
            Button {
                if marked { bookmarks.removeBookmark(videoIdentifier: id, timestamp: playback.position) }
                else { bookmarks.addBookmark(videoIdentifier: id, timestamp: playback.position) }
            } label: {
                Label(marked ? "Remove bookmark" : "Bookmark", systemImage: marked ? "bookmark.fill" : "bookmark")
            }
            Spacer()
            Menu {
                ForEach([1, 5, 15], id: \.self) { minutes in
                    Button("Back \(minutes) min") { playback.seek(to: playback.position - Double(minutes * 60)) }
                    Button("Forward \(minutes) min") { playback.seek(to: playback.position + Double(minutes * 60)) }
                }
            } label: { Label("Skip", systemImage: "clock.arrow.2.circlepath") }
        }
        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
        if !marks.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(marks) { mark in
                        Button(Self.clock(mark.timestamp)) { playback.seek(to: mark.timestamp) }
                            .font(.caption.monospacedDigit()).buttonStyle(.bordered)
                            .contextMenu { Button("Delete bookmark", role: .destructive) { bookmarks.removeBookmark(mark) } }
                    }
                }
            }
        }
    }

    private var queueView: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: Binding(get: { playback.shuffleEnabled }, set: playback.setShuffle)) {
                        Label("Shuffle", systemImage: "shuffle")
                    }
                    Picker(selection: Binding(get: { playback.repeatMode }, set: playback.setRepeat)) {
                        ForEach(AudioRepeatMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    } label: {
                        Label("Repeat", systemImage: playback.repeatMode == .one ? "repeat.1" : "repeat")
                    }
                }
                if let file = playback.currentFile {
                    Section("Now Playing") { queueRow(file) }
                }
                Section("Up Next") {
                    let upcoming = playback.upcoming
                    if upcoming.isEmpty {
                        Text("No upcoming tracks").foregroundStyle(.secondary)
                    } else {
                        ForEach(upcoming) { file in
                            Button {
                                playback.select(file)
                                showQueue = false
                            } label: { queueRow(file) }
                        }
                        .onMove { offsets, destination in
                            var reordered = upcoming
                            reordered.move(fromOffsets: offsets, toOffset: destination)
                            playback.replaceUpcoming(reordered, replacing: upcoming)
                        }
                        .onDelete { offsets in
                            var remaining = upcoming
                            remaining.remove(atOffsets: offsets)
                            playback.replaceUpcoming(remaining, replacing: upcoming)
                        }
                    }
                }
                if let index = playback.index, index > 0 {
                    DisclosureGroup("Previously played") {
                        ForEach(playback.queue.prefix(index)) { file in
                            Button {
                                playback.select(file)
                                showQueue = false
                            } label: { queueRow(file) }
                        }
                    }
                }
            }
            .navigationTitle("Play Queue")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Close queue", systemImage: "xmark") { showQueue = false } }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func queueRow(_ file: AudioFile) -> some View {
        HStack(spacing: 12) {
            AudioCover(file: file).frame(width: 42, height: 42).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading) {
                Text(file.title).foregroundStyle(.primary).lineLimit(2)
                if let artist = file.artist { Text(artist).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(file.formattedDuration).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    static func clock(_ time: Double) -> String {
        guard time.isFinite, time >= 0 else { return "0:00" }
        let value = Int(time)
        if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}
