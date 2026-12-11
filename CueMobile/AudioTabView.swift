import SwiftUI

struct AudioTabView: View {
    @ObservedObject private var service = AudioFileService.shared
    @ObservedObject private var playback = AudioPlaybackController.shared
    @State private var showLocalBrowser = false
    @State private var showDropboxBrowser = false
    @State private var showGoogleDriveBrowser = false
    @State private var showPlayer = false
    @State private var fileToDelete: AudioFile?
    @State private var searchText = ""
    @Binding var shouldRestorePlayback: Bool
    @Binding var restoredState: PlaybackState?

    private var filteredFiles: [AudioFile] {
        service.audioFiles.filter { file in
            searchText.isEmpty || file.title.localizedCaseInsensitiveContains(searchText) ||
                (file.artist?.localizedCaseInsensitiveContains(searchText) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if service.audioFiles.isEmpty {
                    VStack(spacing: 20) {
                        AudioCover(file: nil).frame(width: 145, height: 145)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .shadow(color: .black.opacity(0.12), radius: 10, y: 6)
                        VStack(spacing: 6) {
                            Text("Your audio collection").font(.title2.bold())
                            Text("Import tracks and mixes from Files or iCloud Drive to listen offline.")
                                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        Button("Browse Files", systemImage: "folder") { showLocalBrowser = true }
                            .buttonStyle(.borderedProminent).tint(Color(red: 0.98, green: 0.74, blue: 0.38)).foregroundStyle(.black)
                    }
                    .padding(32)
                } else {
                    List(filteredFiles) { file in
                        Button {
                            if playback.currentFile != file { playback.open(file, queue: filteredFiles) }
                            showPlayer = true
                        } label: {
                            HStack(spacing: 14) {
                                AudioCover(file: file).frame(width: 54, height: 54).clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(file.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                                    Text([file.artist, file.formattedDuration].compactMap { $0 }.joined(separator: " · "))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: file == playback.currentFile && playback.isPlaying ? "waveform" : "play.circle")
                                    .font(.title3).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                        .swipeActions { Button("Remove", role: .destructive) { fileToDelete = file } }
                        .contextMenu {
                            if let current = playback.currentFile, current != file {
                                Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                                    playback.enqueue(file, playNext: true)
                                }
                                Button("Play last", systemImage: "text.line.last.and.arrowtriangle.forward") {
                                    playback.enqueue(file, playNext: false)
                                }
                            }
                            if file.managedFilename == nil, let url = file.fileURL {
                                Button("Save offline", systemImage: "arrow.down.circle") {
                                    Task { await service.importFile(from: url, sourceType: file.sourceType) }
                                }
                            }
                            Button("Remove from Audio", role: .destructive) { fileToDelete = file }
                        }
                    }
                    .listStyle(.plain)
                    .overlay { if filteredFiles.isEmpty { ContentUnavailableView.search(text: searchText) } }
                    .searchable(text: $searchText, prompt: "Tracks and artists")
                }
            }
            .safeAreaInset(edge: .top) {
                Button("Video mixes in Music", systemImage: "play.rectangle.fill") {
                    NotificationCenter.default.post(name: .cueShowVideoMixes, object: nil)
                }.font(.headline).padding(.vertical, 8)
            }
            .navigationTitle("Audio")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Files & iCloud Drive", systemImage: "folder") { showLocalBrowser = true }
                        Button("Dropbox", systemImage: "shippingbox") { showDropboxBrowser = true }
                        Button("Google Drive", systemImage: "externaldrive") { showGoogleDriveBrowser = true }
                    } label: { Label("Import audio", systemImage: "plus") }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let file = playback.currentFile {
                    HStack(spacing: 10) {
                        Button { showPlayer = true } label: {
                            HStack(spacing: 10) {
                                AudioCover(file: file).frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 7))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    Text(AudioPlayerView.clock(playback.position) + " / " + AudioPlayerView.clock(file.duration))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }.contentShape(Rectangle())
                        }
                        Button(action: playback.toggle) {
                            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
                    }
                    .buttonStyle(.plain).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding(.horizontal).padding(.bottom, 4)
                }
            }
            .overlay { if service.isLoading { ProgressView("Saving audio…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
            .sheet(isPresented: $showLocalBrowser) {
                LocalAudioBrowserView(onImport: { urls in
                    showLocalBrowser = false
                    Task {
                        var errors: [String] = []
                        for url in urls {
                            await service.importFile(from: url, sourceType: .files)
                            if let error = service.importError { errors.append(error) }
                        }
                        service.importError = errors.isEmpty ? nil : errors.joined(separator: "\n")
                    }
                }, onDismiss: { showLocalBrowser = false })
            }
            .sheet(isPresented: $showDropboxBrowser) {
                CloudFileBrowserView(provider: .dropbox, onImport: { url, source in
                    await service.importFile(from: url, sourceType: source)
                }, onDismiss: { showDropboxBrowser = false })
            }
            .sheet(isPresented: $showGoogleDriveBrowser) {
                CloudFileBrowserView(provider: .googleDrive, onImport: { url, source in
                    await service.importFile(from: url, sourceType: source)
                }, onDismiss: { showGoogleDriveBrowser = false })
            }
            .fullScreenCover(isPresented: $showPlayer) { AudioPlayerView { showPlayer = false } }
            .alert("Import issue", isPresented: Binding(get: { service.importError != nil && !service.isLoading }, set: { if !$0 { service.importError = nil } })) {
                Button("OK") { service.importError = nil }
            } message: { Text(service.importError ?? "") }
            .confirmationDialog("Remove from Audio?", isPresented: Binding(get: { fileToDelete != nil }, set: { if !$0 { fileToDelete = nil } }), presenting: fileToDelete) { file in
                Button("Remove", role: .destructive) { service.removeFile(file) }
            } message: { file in Text("Remove “\(file.title)” and its imported copy from this device?") }
        }
        .onChange(of: shouldRestorePlayback, initial: true) { _, restore in
            guard restore, let state = restoredState, state.source == .audioFile else { return }
            if let file = service.audioFiles.first(where: { $0.id == state.identifier }) {
                playback.restore(file, library: service.audioFiles, position: state.position)
                showPlayer = true
            }
            shouldRestorePlayback = false
        }
    }
}
