import AVFoundation
import Combine
import MediaPlayer
import SwiftUI
import WebKit

struct SoundCloudPlayerView: View {
    let track: SoundCloudTrack
    let allTracks: [SoundCloudTrack]
    let onDismiss: () -> Void
    let onTrackChange: ((SoundCloudTrack) -> Void)?
    let onLibraryCopy: (Mix) -> Void

    @ObservedObject private var library = LibraryDownloads.shared
    @ObservedObject private var service = SoundCloudService.shared
    @ObservedObject private var bookmarks = BookmarkManager.shared
    @StateObject private var widget = SoundCloudWidgetController()
    @State private var widgetGeneration = 0
    @State private var liked = false
    @State private var updatingLike = false
    @State private var likeError: String?
    @State private var scrub: Double?
    @State private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var bookmarkID: String { "soundcloud_" + String(track.id) }
    private var index: Int? { allTracks.firstIndex { $0.id == track.id } }
    private var duration: Double { widget.duration ?? track.durationInSeconds }
    private var position: Double { scrub ?? widget.position }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 16) {
                        AsyncImage(url: track.artworkURL.flatMap(URL.init(string:))) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.orange.opacity(0.16).overlay { Image(systemName: "waveform").font(.title).foregroundStyle(.orange) }
                        }
                        .frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(track.title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                            Text(track.user?.username ?? "SoundCloud").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    if let url = track.webURL {
                        SoundCloudWidgetView(url: url, controller: widget, startPosition: resumePosition)
                            .id(widgetGeneration)
                            .frame(height: 166)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        if let error = widget.error {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(error).font(.subheadline)
                                Button("Retry SoundCloud player") {
                                    widget.error = nil
                                    widget.ready = false
                                    widget.playing = false
                                    widget.finished = false
                                    widgetGeneration += 1
                                }
                            }
                        }
                        Link("Open in SoundCloud", destination: url).font(.subheadline)
                    }
                    if let copy = library.items.first(where: { $0.sourceURL?.absoluteString == track.permalinkURL && $0.sourceURL != nil }) {
                        Button { onLibraryCopy(copy) } label: {
                            Label("Play library copy", systemImage: "music.note.list")
                        }
                        .buttonStyle(.bordered)
                    }
                    VStack(spacing: 4) {
                        Slider(value: Binding(get: { min(max(0, position), max(1, duration)) }, set: { scrub = $0 }),
                               in: 0...max(1, duration)) { editing in
                            if !editing, let scrub { widget.seek(scrub); self.scrub = nil }
                        }
                        .disabled(!widget.ready)
                        .accessibilityLabel("Playback position")
                        HStack {
                            Text(timestamp(position))
                            Spacer()
                            Text(timestamp(duration))
                        }
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    HStack {
                        control("Previous track", image: "backward.end.fill", enabled: (index ?? 0) > 0) { change(-1) }
                        Spacer()
                        control("Back 30 seconds", image: "gobackward.30", enabled: widget.ready) { seekBy(-30) }
                        Spacer()
                        Button {
                            widget.setPlaying(!widget.playing)
                        } label: {
                            Image(systemName: widget.playing ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 54)).foregroundStyle(.orange)
                        }
                        .accessibilityLabel(widget.playing ? "Pause" : "Play")
                        .disabled(!widget.ready)
                        Spacer()
                        control("Forward 30 seconds", image: "goforward.30", enabled: widget.ready) { seekBy(30) }
                        Spacer()
                        control("Next track", image: "forward.end.fill", enabled: index.map { $0 + 1 < allTracks.count } ?? false) { change(1) }
                    }
                    HStack {
                        Button {
                            if bookmarks.hasBookmark(videoIdentifier: bookmarkID, timestamp: widget.position) {
                                bookmarks.removeBookmark(videoIdentifier: bookmarkID, timestamp: widget.position)
                            } else {
                                bookmarks.addBookmark(videoIdentifier: bookmarkID, timestamp: widget.position)
                            }
                        } label: {
                            Label(bookmarks.hasBookmark(videoIdentifier: bookmarkID, timestamp: widget.position) ? "Remove bookmark" : "Bookmark",
                                  systemImage: "bookmark")
                        }
                        .disabled(!widget.ready)
                        Spacer()
                        Menu {
                            ForEach([5, 15], id: \.self) { minutes in
                                Button("Back " + String(minutes) + " minutes") { seekBy(-Double(minutes * 60)) }
                                Button("Forward " + String(minutes) + " minutes") { seekBy(Double(minutes * 60)) }
                            }
                            Divider()
                            if let previous = bookmarks.previousBookmark(videoIdentifier: bookmarkID, beforeTimestamp: widget.position) {
                                Button("Previous bookmark") { widget.seek(previous.timestamp) }
                            }
                            if let next = bookmarks.nextBookmark(videoIdentifier: bookmarkID, afterTimestamp: widget.position) {
                                Button("Next bookmark") { widget.seek(next.timestamp) }
                            }
                        } label: { Label("Jump", systemImage: "forward") }
                        .disabled(!widget.ready)
                        if service.isAuthenticated {
                            Spacer()
                            Button { toggleLike() } label: {
                                Label(liked ? "Liked" : "Like", systemImage: liked ? "heart.fill" : "heart")
                            }.disabled(updatingLike)
                        }
                    }
                    if let likeError { Text(likeError).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(bookmarks.bookmarks(for: bookmarkID)) { mark in
                        HStack {
                            Button { widget.seek(mark.timestamp) } label: {
                                Label(timestamp(mark.timestamp), systemImage: "bookmark.fill").font(.body.monospacedDigit())
                            }
                            Spacer()
                            Button(role: .destructive) { bookmarks.removeBookmark(mark) } label: { Image(systemName: "trash") }
                                .accessibilityLabel("Delete bookmark")
                        }
                    }
                }
                .padding(22)
            }
            .tint(.orange)
            .navigationTitle("SoundCloud")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Close", action: onDismiss) } }
        }
        .task { liked = await service.isTrackLiked(track.id) }
        .task {
            if !library.items.contains(where: { $0.sourceURL?.host == "soundcloud.com" }) {
                await library.refresh()
            }
        }
        .onChange(of: widget.playing) { _, playing in
            if playing {
                CuePlaybackFocus.claim(.soundcloud)
                installRemoteCommands()
            }
            saveProgress()
            updateNowPlaying()
        }
        .onChange(of: widget.position) { old, new in
            if Int(old / 10) != Int(new / 10), CuePlaybackFocus.current == .soundcloud {
                saveProgress()
                updateNowPlaying()
            }
        }
        .onChange(of: widget.finished) { _, finished in
            if finished, CuePlaybackFocus.current == .soundcloud { change(1) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cuePlaybackFocusChanged)) { notice in
            guard notice.object as? String != CuePlaybackFocus.Source.soundcloud.rawValue else { return }
            widget.setPlaying(false)
            removeRemoteCommands()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            saveProgress()
            if CuePlaybackFocus.current == .soundcloud { PlaybackStateManager.shared.saveImmediately() }
        }
        .onDisappear {
            if widget.position > 0 { bookmarks.savePlaybackProgress(videoIdentifier: bookmarkID, timestamp: widget.position) }
            widget.setPlaying(false)
            removeRemoteCommands()
            if CuePlaybackFocus.current == .soundcloud { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        }
    }

    private var resumePosition: Double {
        if let state = PlaybackStateManager.shared.getLastPlaybackState(), state.source == .soundcloud,
           state.identifier == String(track.id) { return state.position }
        return bookmarks.getPlaybackProgress(videoIdentifier: bookmarkID)
    }

    private func control(_ title: String, image: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: image).font(.title2).frame(minWidth: 36, minHeight: 44) }
            .accessibilityLabel(title).disabled(!enabled)
    }

    private func timestamp(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    private func change(_ offset: Int) {
        guard let index, allTracks.indices.contains(index + offset) else { return }
        widget.setPlaying(false)
        onTrackChange?(allTracks[index + offset])
    }

    private func seekBy(_ seconds: Double) { widget.seek(max(0, min(duration, widget.position + seconds))) }

    private func toggleLike() {
        updatingLike = true
        likeError = nil
        Task {
            defer { updatingLike = false }
            do {
                if liked { try await service.unlikeTrack(track.id) } else { try await service.likeTrack(track.id) }
                liked.toggle()
            } catch { likeError = error.localizedDescription }
        }
    }

    private func saveProgress() {
        guard CuePlaybackFocus.current == .soundcloud, widget.ready else { return }
        bookmarks.savePlaybackProgress(videoIdentifier: bookmarkID, timestamp: widget.position)
        PlaybackStateManager.shared.saveSoundCloudPlayback(track: track, position: widget.position, isPlaying: widget.playing)
    }

    private func updateNowPlaying() {
        guard CuePlaybackFocus.current == .soundcloud else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.user?.username ?? "SoundCloud",
            MPMediaItemPropertyPlaybackDuration: duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: widget.position,
            MPNowPlayingInfoPropertyPlaybackRate: widget.playing ? 1.0 : 0.0
        ]
    }

    private func installRemoteCommands() {
        guard remoteTargets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, action: @escaping () -> Void) {
            command.isEnabled = true
            let target = command.addTarget { _ in
                Task { @MainActor in if CuePlaybackFocus.current == .soundcloud { action() } }
                return .success
            }
            remoteTargets.append((command, target))
        }
        bind(center.playCommand) { widget.setPlaying(true) }
        bind(center.pauseCommand) { widget.setPlaying(false) }
        bind(center.togglePlayPauseCommand) { widget.setPlaying(!widget.playing) }
        bind(center.nextTrackCommand) { change(1) }
        bind(center.previousTrackCommand) { change(-1) }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipBackwardCommand.preferredIntervals = [30]
        bind(center.skipForwardCommand) { seekBy(30) }
        bind(center.skipBackwardCommand) { seekBy(-30) }
    }

    private func removeRemoteCommands() {
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets.removeAll()
    }
}

@MainActor
private final class SoundCloudWidgetController: ObservableObject {
    weak var webView: WKWebView?
    @Published var ready = false
    @Published var playing = false
    @Published var finished = false
    @Published var position = 0.0
    @Published var duration: Double?
    @Published var error: String?

    func setPlaying(_ desired: Bool) {
        webView?.evaluateJavaScript(desired ? "widget.play()" : "widget.pause()")
    }
    func seek(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        webView?.evaluateJavaScript("widget.seekTo(" + String(Int(seconds * 1000)) + ")")
    }
}

private struct SoundCloudWidgetView: UIViewRepresentable {
    let url: URL
    @ObservedObject var controller: SoundCloudWidgetController
    let startPosition: Double

    func makeCoordinator() -> Coordinator { Coordinator(controller) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(context.coordinator, name: "soundcloud")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        controller.webView = webView
        webView.navigationDelegate = context.coordinator
        webView.scrollView.isScrollEnabled = false
        var iframe = URLComponents(string: "https://w.soundcloud.com/player/")!
        iframe.queryItems = [URLQueryItem(name: "url", value: url.absoluteString),
                             URLQueryItem(name: "color", value: "#ff5500"),
                             URLQueryItem(name: "show_comments", value: "false")]
        let source = iframe.url!.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
        let start = startPosition.isFinite ? Int(max(0, startPosition) * 1000) : 0
        let html = """
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0}iframe{border:0;width:100%;height:166px}</style>
        <iframe id="sc" allow="autoplay" src="\(source)"></iframe>
        <script>
        function notify(event,value) { window.webkit.messageHandlers.soundcloud.postMessage({event,value}); }
        let timeout = setTimeout(() => notify('error',true), 20000);
        </script>
        <script src="https://w.soundcloud.com/player/api.js" onerror="notify('error',true)"></script>
        <script>
        var widget = SC.Widget('sc');
        const events = SC.Widget.Events;
        widget.bind(events.READY, () => {
          clearTimeout(timeout);
          notify('ready', 0);
          widget.getDuration(ms => notify('ready', ms));
          if (\(start) > 0) widget.seekTo(\(start));
          widget.play();
        });
        widget.bind(events.PLAY, () => notify('play',true));
        widget.bind(events.PAUSE, () => notify('play',false));
        widget.bind(events.PLAY_PROGRESS, data => notify('position', data.currentPosition));
        widget.bind(events.SEEK, data => notify('position', data.currentPosition));
        widget.bind(events.FINISH, () => notify('finish',true));
        widget.bind(events.ERROR, () => notify('error',true));
        </script>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://ricburton.com"))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "soundcloud")
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let controller: SoundCloudWidgetController
        init(_ controller: SoundCloudWidgetController) { self.controller = controller }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any],
                  let event = body["event"] as? String else { return }
            switch event {
            case "ready":
                controller.error = nil
                controller.ready = true
                if let ms = body["value"] as? Double, ms > 0 { controller.duration = ms / 1000 }
            case "play":
                controller.playing = body["value"] as? Bool ?? false
                if controller.playing { controller.finished = false }
            case "position":
                if let ms = body["value"] as? Double, ms.isFinite, ms >= 0 { controller.position = ms / 1000 }
            case "finish":
                controller.playing = false
                controller.finished = true
            case "error": failed()
            default: break
            }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed() }
        private func failed() {
            controller.ready = false
            controller.playing = false
            controller.error = "SoundCloud couldn’t play this track in Cue."
        }
    }
}
