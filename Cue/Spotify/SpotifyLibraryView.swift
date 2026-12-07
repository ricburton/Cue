import SwiftUI

/// Shared native surface for iPhone and Mac. Spotify artwork always links back to Spotify.
struct SpotifyLibraryView: View {
    @ObservedObject private var spotify = SpotifyService.shared
    @ObservedObject private var player = SpotifyEmbeddedPlayer.shared
    @Environment(\.openURL) private var openURL
    @State private var clientID = ""
    @State private var query = ""
    @State private var section = "Playlists"
    @State private var selectedPlaylist: SpotifyPlaylist?
    @State private var seekPosition = 0.0
    @State private var isSeeking = false
    var beforePlayback: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            if spotify.isConnected { connectedLibrary } else { signIn }
        }
        .navigationTitle("Spotify")
        .toolbar {
            if spotify.isConnected {
                Button { Task { await reload() } } label: { Label("Refresh Spotify", systemImage: "arrow.clockwise") }
                    .disabled(spotify.isBusy)
                Menu {
                    Text(spotify.accountName)
                    Button("Reconnect Spotify") { spotify.connect(clientID: spotify.configuredClientID) }
                        .disabled(spotify.isBusy)
                    Button("Disconnect Spotify", role: .destructive) { player.stop(); spotify.disconnect() }
                } label: { Label("Spotify account", systemImage: "person.crop.circle") }
            }
        }
        .safeAreaInset(edge: .bottom) { if spotify.isConnected { playbackBar } }
        .overlay(alignment: .top) {
            if spotify.isBusy {
                HStack {
                    ProgressView()
                    if spotify.isAuthenticating {
                        Text("Connecting to Spotify…").font(.caption)
                        Button("Cancel") { spotify.cancelSignIn() }
                    }
                }.padding(8).background(.regularMaterial, in: Capsule())
            }
        }
        .alert("Spotify", isPresented: Binding(get: { spotify.errorMessage != nil }, set: { if !$0 { spotify.errorMessage = nil } })) {
            Button("OK") { spotify.errorMessage = nil }
        } message: { Text(spotify.errorMessage ?? "") }
        .task(id: spotify.connectionRevision) {
            if spotify.isConnected { player.start() } else { player.stop() }
        }
        .task(id: spotify.isConnected) {
            clientID = spotify.configuredClientID
            guard spotify.isConnected else { return }
            await reload()
        }
    }

    private var signIn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Image(systemName: "music.note.list").font(.system(size: 44)).foregroundStyle(.green)
                Text("Your Spotify, in Cue").font(.title.bold())
                Text("Browse your playlists, liked songs, and search. Play Spotify audio here in Cue.")
                    .foregroundStyle(.secondary)
                #if os(macOS)
                if spotify.configuredClientID.isEmpty {
                    TextField("Spotify Client ID", text: $clientID)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("spotify.clientID")
                }
                #endif
                Button { spotify.connect(clientID: clientID) } label: {
                    #if os(iOS)
                    Text("Connect Spotify").font(.headline).frame(maxWidth: .infinity)
                    #else
                    Text("Connect Spotify")
                    #endif
                }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(spotify.isBusy)
                    .accessibilityIdentifier("spotify.connect")
                Text("Playback requires Spotify Premium. Sign in separately on each device.")
                    .font(.footnote).foregroundStyle(.secondary)
                #if os(macOS)
                if spotify.configuredClientID.isEmpty {
                    Link("Spotify developer dashboard", destination: URL(string: "https://developer.spotify.com/dashboard")!)
                    Text("Register this redirect URI:").font(.footnote).foregroundStyle(.secondary)
                    Text(SpotifyService.redirectURI).font(.footnote.monospaced()).textSelection(.enabled)
                }
                #endif
            }
            .padding(28).frame(maxWidth: 520, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    private var connectedLibrary: some View {
        VStack(spacing: 12) {
            Picker("Browse Spotify", selection: $section) {
                Text("Playlists").tag("Playlists")
                Text("Liked songs").tag("Liked songs")
                Text("Search").tag("Search")
            }
            .pickerStyle(.segmented).padding(.horizontal)
            .disabled(spotify.isBusy)
            .onChange(of: section) { _, _ in selectedPlaylist = nil; Task { await reload() } }
            if section == "Search" {
                HStack {
                    TextField("Search Spotify songs", text: $query).textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await reload() } }
                    Button("Search") { Task { await reload() } }.disabled(spotify.isBusy || query.isEmpty)
                }.padding(.horizontal)
            }
            if let playlist = selectedPlaylist {
                HStack {
                    Button { selectedPlaylist = nil; Task { await reload() } } label: { Label("Playlists", systemImage: "chevron.left") }
                    Spacer()
                    Text(playlist.name).font(.headline).lineLimit(1)
                    if let url = playlist.external_urls?["spotify"] {
                        Link(destination: url) { Image(systemName: "arrow.up.right") }
                            .accessibilityLabel("Open playlist in Spotify")
                    }
                    Button { play(playlist.uri, context: true) } label: { Label("Play playlist", systemImage: "play.fill") }
                        .disabled(spotify.isBusy || player.deviceID.isEmpty)
                }.padding(.horizontal)
            }
            List {
                if section == "Playlists" && selectedPlaylist == nil {
                    ForEach(spotify.playlists) { playlist in
                        HStack(spacing: 12) {
                            artwork(playlist.images?.first?.url)
                            Button(playlist.name) {
                                selectedPlaylist = playlist
                                Task { await spotify.loadTracks(playlist: playlist) }
                            }.buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading)
                                .disabled(spotify.isBusy)
                            if let url = playlist.external_urls?["spotify"] {
                                Link(destination: url) { Image(systemName: "arrow.up.right") }.accessibilityLabel("Open \(playlist.name) in Spotify")
                            }
                        }.accessibilityElement(children: .contain)
                    }
                } else {
                    // A playlist can repeat a track, and Spotify local tracks may have no ID.
                    ForEach(Array(spotify.tracks.enumerated()), id: \.offset) { _, track in
                        HStack(spacing: 12) {
                            artwork(track.album?.images.first?.url)
                            Button { play(track.uri) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(track.name).lineLimit(1)
                                    Text(track.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(spotify.isBusy || player.deviceID.isEmpty || track.is_playable == false || track.uri.hasPrefix("spotify:local:"))
                            Button { Task { await spotify.queueInCue(track.uri, deviceID: player.deviceID) } } label: {
                                Image(systemName: "text.badge.plus")
                            }.buttonStyle(.plain).accessibilityLabel("Add \(track.name) to queue")
                                .disabled(spotify.isBusy || player.deviceID.isEmpty || track.is_playable == false || track.uri.hasPrefix("spotify:local:"))
                            if let url = track.link {
                                Link(destination: url) { Image(systemName: "arrow.up.right") }.accessibilityLabel("Open \(track.name) in Spotify")
                            }
                        }.accessibilityElement(children: .contain)
                            .contextMenu {
                                Button("Add to queue") {
                                    Task { await spotify.queueInCue(track.uri, deviceID: player.deviceID) }
                                }.disabled(spotify.isBusy || player.deviceID.isEmpty || track.is_playable == false || track.uri.hasPrefix("spotify:local:"))
                            }
                    }
                }
                if spotify.nextPage != nil {
                    Button("Load more") {
                        Task { await spotify.loadMore(showingPlaylists: section == "Playlists" && selectedPlaylist == nil,
                            liked: section == "Liked songs", searching: section == "Search") }
                    }.disabled(spotify.isBusy)
                }
                if !spotify.isBusy && (section == "Playlists" && selectedPlaylist == nil ? spotify.playlists.isEmpty : spotify.tracks.isEmpty) {
                    Text(section == "Search" && query.isEmpty ? "Search for a song or artist." : "No items to show.")
                        .foregroundStyle(.secondary)
                }
            }
            .listStyle(.plain)
        }.padding(.top, 12)
    }

    private func artwork(_ url: URL?) -> some View {
        AsyncImage(url: url) { image in image.resizable().scaledToFill() } placeholder: {
            Image(systemName: "music.note").frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
        }.frame(width: 48, height: 48).clipped().accessibilityHidden(true)
    }

    private var playbackBar: some View {
        VStack(spacing: 10) {
            if !spotify.permitsInAppPlayback {
                Text("Reconnect Spotify to play audio in Cue.").font(.subheadline)
                Button("Enable playback in Cue") { spotify.connect(clientID: spotify.configuredClientID) }
                    .buttonStyle(.borderedProminent).disabled(spotify.isBusy)
            } else {
                HStack {
                    Label(player.status, systemImage: "speaker.wave.2")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if player.deviceID.isEmpty {
                        Button("Try again") { player.retry() }.disabled(spotify.isBusy)
                    }
                }
                // Keep the SDK attached while playing. iOS requires an actual tap in its audio element.
                SpotifyAudioActivationView().frame(height: player.needsAudioTap ? 48 : 1)
                    .accessibilityHidden(!player.needsAudioTap)
                if let failure = player.failure {
                    Text(failure).font(.caption).foregroundStyle(.secondary)
                    Button("Reconnect Spotify") { spotify.connect(clientID: spotify.configuredClientID) }
                        .disabled(spotify.isBusy)
                }
                if let state = player.state {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(state.track_window.current_track.name).font(.headline).lineLimit(1)
                            Text(state.track_window.current_track.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Button { control("previous") } label: { Image(systemName: "backward.end.fill") }.accessibilityLabel("Previous Spotify track")
                        Button { control(state.paused ? "resume" : "pause") } label: {
                            Image(systemName: state.paused ? "play.fill" : "pause.fill")
                        }.accessibilityLabel(state.paused ? "Resume Spotify in Cue" : "Pause Spotify in Cue")
                        Button { control("next") } label: { Image(systemName: "forward.end.fill") }.accessibilityLabel("Next Spotify track")
                    }.disabled(spotify.isBusy || player.deviceID.isEmpty)
                    HStack {
                        Text(time(isSeeking ? seekPosition : state.position)).font(.caption.monospacedDigit())
                        Slider(value: Binding(get: { isSeeking ? seekPosition : state.position },
                            set: { seekPosition = $0 }), in: 0...max(1, state.duration)) { editing in
                            if editing { seekPosition = state.position; isSeeking = true }
                            else { isSeeking = false; Task { await player.command("seek", position: seekPosition) } }
                        }.accessibilityLabel("Spotify playback position")
                            .accessibilityAdjustableAction { direction in
                                let offset = direction == .increment ? 15_000.0 : -15_000.0
                                let position = min(state.duration, max(0, state.position + offset))
                                Task { await player.command("seek", position: position) }
                            }
                        Text(time(state.duration)).font(.caption.monospacedDigit())
                    }
                    if let next = state.track_window.next_tracks.first {
                        Text("Up next: \(next.name) · \(next.subtitle)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }.padding().background(.regularMaterial)
    }

    private func time(_ milliseconds: Double) -> String {
        let seconds = max(0, Int(milliseconds / 1000))
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }

    private func reload() async {
        if section == "Playlists" {
            if let playlist = selectedPlaylist { await spotify.loadTracks(playlist: playlist) }
            else { await spotify.loadLibrary() }
        } else if section == "Search" {
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { spotify.clearSearch(); return }
            await spotify.loadTracks(search: query)
        } else { await spotify.loadTracks() }
    }
    private func play(_ uri: String, context: Bool = false) {
        guard !player.deviceID.isEmpty else { return }
        let queue: [String]
        if let index = spotify.tracks.firstIndex(where: { $0.uri == uri }) {
            queue = spotify.tracks[index...].filter { $0.is_playable != false && !$0.uri.hasPrefix("spotify:local:") }
                .prefix(100).map(\.uri)
        } else { queue = [uri] }
        Task {
            await spotify.playInCue(deviceID: player.deviceID, uris: context ? nil : queue,
                context: context ? uri : nil, beforePlayback: beforePlayback)
        }
    }
    private func control(_ action: String) {
        Task {
            if action == "resume" { beforePlayback() }
            await player.command(action)
        }
    }
}
