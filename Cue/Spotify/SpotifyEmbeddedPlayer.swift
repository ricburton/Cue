import Combine
import OSLog
import SwiftUI
import WebKit

/// The official Spotify SDK owns the encrypted stream and audio output in Cue's WebKit process.
/// No Spotify audio URLs, keys, decoded samples, or media cache are exposed to Cue.
@MainActor
final class SpotifyEmbeddedPlayer: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = SpotifyEmbeddedPlayer()
    @Published private(set) var deviceID = ""
    @Published private(set) var state: SpotifyLocalPlaybackState?
    @Published private(set) var status = "Connect Spotify to play in Cue."
    @Published private(set) var failure: String?
    @Published private(set) var needsAudioTap = true
    private var session = UUID().uuidString
    private var poller: Task<Void, Never>?
    private let logger = Logger(subsystem: "Cue", category: "SpotifyPlayer")
    private var startedRevision: UUID?
    lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        #if os(iOS)
        config.allowsInlineMediaPlayback = true
        #endif
        config.userContentController.add(PlayerMessageProxy(self), name: "cuePlayer")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        #if os(iOS)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        #endif
        return view
    }()

    func start() {
        let spotify = SpotifyService.shared
        guard spotify.isConnected, spotify.permitsInAppPlayback else { stop(); return }
        guard startedRevision != spotify.connectionRevision else { return }
        stop()
        startedRevision = spotify.connectionRevision
        failure = nil; status = "Preparing Spotify audio in Cue…"
        webView.loadHTMLString(Self.document(session: session), baseURL: URL(string: "https://cuemix.app"))
        poller = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                if !self.deviceID.isEmpty { try? await self.javascript("return window.cuePlayback?.getState();") }
            }
        }
    }

    func stop() {
        poller?.cancel(); poller = nil
        if startedRevision != nil { webView.loadHTMLString("", baseURL: nil) }
        startedRevision = nil; session = UUID().uuidString
        deviceID = ""; state = nil; failure = nil; needsAudioTap = true
        status = "Connect Spotify to play in Cue."
    }

    func retry() { startedRevision = nil; start() }

    func command(_ action: String, position: Double? = nil) async {
        guard !deviceID.isEmpty else { return }
        do {
            try await javascript("return window.cuePlayback.command(action, position);",
                                 arguments: ["action": action, "position": position ?? 0])
        } catch { failure = "Spotify couldn't complete that playback action. Try again." }
    }

    private func javascript(_ body: String, arguments: [String: Any] = [:]) async throws {
        _ = try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .page)
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        // Remote SDK frames cannot ask the native bridge for credentials.
        guard message.frameInfo.isMainFrame,
              let value = message.body as? [String: Any], value["session"] as? String == session,
              let event = value["event"] as? String else { return }
        let data = value["data"] as? [String: Any] ?? [:]
        switch event {
        case "token":
            guard let requestID = data["id"] as? String else { return }
            let attempt = session
            Task { [weak self] in
                guard let self else { return }
                do {
                    let token = try await SpotifyService.shared.inAppPlaybackToken()
                    guard self.session == attempt else { return }
                    try await self.javascript("window.cuePlayback.token(id, token);",
                        arguments: ["id": requestID, "token": token])
                } catch {
                    guard self.session == attempt else { return }
                    self.failure = "Reconnect Spotify to enable audio in Cue."
                }
            }
        case "ready":
            deviceID = data["device_id"] as? String ?? ""
            failure = nil
            status = "Ready to play in Cue"
            logger.info("Official Spotify SDK registered Cue's local playback device")
        case "not_ready":
            deviceID = ""; state = nil; status = "Spotify's connection was interrupted. Try again."
        case "state":
            if let encoded = try? JSONSerialization.data(withJSONObject: data),
               let current = try? JSONDecoder().decode(SpotifyLocalPlaybackState.self, from: encoded) {
                if state?.paused != current.paused {
                    let paused = current.paused
                    webView.requestMediaPlaybackState { [weak self] media in
                        self?.logger.info("Local SDK paused=\(paused); WebKit media state=\(media.rawValue)")
                    }
                }
                if !current.paused || state?.track_window.current_track.uri != current.track_window.current_track.uri {
                    failure = nil
                }
                state = current
                status = current.paused ? "Paused in Cue" : "Playing in Cue"
            } else { state = nil }
        case "activated": needsAudioTap = false
        case "autoplay_failed": needsAudioTap = true; status = "Tap Enable audio, then play a song."
        case "initialization_error":
            deviceID = ""; failure = "Spotify audio isn't supported by this device's embedded player."
            logger.error("Official Spotify SDK initialization_error; no local audio available")
        case "authentication_error": failure = "Reconnect Spotify to enable audio in Cue."
        case "account_error": failure = "Playing Spotify in Cue requires Spotify Premium."
        case "playback_error": failure = "Spotify couldn't play this song in Cue. Try another song."
        case "script_error": failure = "Spotify's player couldn't load. Check your connection and try again."
        default: break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Keep the main document local and immutable. The official SDK creates its own encrypted-media iframe.
        if navigationAction.targetFrame?.isMainFrame != false {
            let url = navigationAction.request.url
            decisionHandler(url?.absoluteString == "about:blank" || url?.host == "cuemix.app" ? .allow : .cancel)
        } else {
            decisionHandler(navigationAction.request.url?.scheme == "https" &&
                navigationAction.request.url?.host == "sdk.scdn.co" ? .allow : .cancel)
        }
    }

    static func document(session: String) -> String {
        let nonce = UUID().uuidString
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-\(nonce)' https://sdk.scdn.co; frame-src https://sdk.scdn.co; style-src 'unsafe-inline'">
        <style>:root{color-scheme:light dark}body{margin:0;font:16px -apple-system;text-align:center;background:transparent}button{border:0;border-radius:9px;padding:12px 22px;background:#1db954;color:#092b14;font-weight:600;font-size:16px;cursor:pointer}button:disabled{opacity:.5}</style>
        </head><body><button id="audio" disabled>Enable audio</button>
        <script nonce="\(nonce)">
        (()=>{
          const session='\(session)', pending=new Map(); let player;
          const report=(event,data={})=>window.webkit.messageHandlers.cuePlayer.postMessage({session,event,data});
          const sendState=state=>report('state',state || {});
          window.cuePlayback={
            token:(id,token)=>{const cb=pending.get(id);pending.delete(id);if(cb)cb(token)},
            getState:async()=>{if(player)sendState(await player.getCurrentState())},
            command:async(action,position)=>{
              if(!player)throw Error('Player unavailable');
              switch(action){case 'pause':await player.pause();break;case 'resume':await player.resume();break;
                case 'next':await player.nextTrack();break;case 'previous':await player.previousTrack();break;
                case 'seek':await player.seek(Math.max(0,position));break;default:throw Error('Unknown command')}
              sendState(await player.getCurrentState());
            }
          };
          document.getElementById('audio').onclick=async()=>{
            try {
              await player.activateElement();
              report('activated');
              const state=await player.getCurrentState();
              if(state?.paused && state.track_window?.current_track)await player.resume();
            } catch {report('autoplay_failed')}
          };
          window.onSpotifyWebPlaybackSDKReady=()=>{
            player=new Spotify.Player({name:'Cue',enableMediaSession:true,
              getOAuthToken:cb=>{const id=crypto.randomUUID();pending.set(id,cb);report('token',{id})}});
            player.addListener('ready',data=>{report('ready',data);document.getElementById('audio').disabled=false});
            player.addListener('not_ready',data=>report('not_ready',data));
            player.addListener('player_state_changed',sendState);
            for(const name of ['initialization_error','authentication_error','account_error','playback_error','autoplay_failed'])
              player.addListener(name,()=>report(name));
            player.connect().then(ok=>{if(!ok)report('script_error')}).catch(()=>report('script_error'));
          };
          window.addEventListener('pagehide',()=>{if(player)player.disconnect();pending.clear()});
          const script=document.createElement('script');script.src='https://sdk.scdn.co/spotify-player.js';
          script.onerror=()=>report('script_error');document.head.appendChild(script);
        })();
        </script></body></html>
        """
    }
}

@MainActor private final class PlayerMessageProxy: NSObject, WKScriptMessageHandler {
    weak var player: SpotifyEmbeddedPlayer?
    init(_ player: SpotifyEmbeddedPlayer) { self.player = player }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        player?.receive(message)
    }
}

#if os(macOS)
struct SpotifyAudioActivationView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { SpotifyEmbeddedPlayer.shared.webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
struct SpotifyAudioActivationView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { SpotifyEmbeddedPlayer.shared.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
