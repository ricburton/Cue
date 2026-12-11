//
//  YouTubePlayerView.swift
//  Cue
//
//  Embedded YouTube player using WKWebView and IFrame API
//

import SwiftUI
import WebKit

struct YouTubePlayerView: UIViewRepresentable {
    let videoId: String
    @Binding var isPlaying: Bool
    @Binding var currentTime: Double
    @Binding var duration: Double
    let onReady: (() -> Void)?
    let onStateChange: ((YouTubePlayerState) -> Void)?
    let onError: ((Int) -> Void)?

    // Store reference to webView for seeking
    class WebViewHolder {
        weak var webView: WKWebView?
    }
    static let holder = WebViewHolder()

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isPlaying: $isPlaying,
            currentTime: $currentTime,
            duration: $duration,
            onReady: onReady,
            onStateChange: onStateChange,
            onError: onError
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsAirPlayForMediaPlayback = true

        // Enable fullscreen
        configuration.preferences.isElementFullscreenEnabled = true

        // Add message handlers
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "playerStateChange")
        contentController.add(context.coordinator, name: "playerTimeUpdate")
        contentController.add(context.coordinator, name: "playerReady")
        contentController.add(context.coordinator, name: "playerDuration")
        contentController.add(context.coordinator, name: "playerError")
        configuration.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.navigationDelegate = context.coordinator

        // Store reference
        YouTubePlayerView.holder.webView = webView
        context.coordinator.webView = webView

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // Only load if video ID changed
        if context.coordinator.currentVideoId != videoId {
            context.coordinator.currentVideoId = videoId
            context.coordinator.loadPlayer(in: webView, videoId: videoId)
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        if holder.webView === webView { holder.webView = nil }
    }

    // MARK: - Player Control Methods

    static func play() {
        holder.webView?.evaluateJavaScript("player.playVideo();") { _, error in
            if let error = error {
                print("YouTube: Play error: \(error)")
            }
        }
    }

    static func pause() {
        holder.webView?.evaluateJavaScript("player.pauseVideo();") { _, error in
            if let error = error {
                print("YouTube: Pause error: \(error)")
            }
        }
    }

    static func seekTo(_ seconds: Double) {
        holder.webView?.evaluateJavaScript("player.seekTo(\(seconds), true);") { _, error in
            if let error = error {
                print("YouTube: Seek error: \(error)")
            } else {
                print("YouTube: Seeked to \(Int(seconds))s")
            }
        }
    }

    static func togglePlayPause() {
        holder.webView?.evaluateJavaScript("""
            if (player.getPlayerState() === YT.PlayerState.PLAYING) {
                player.pauseVideo();
            } else {
                player.playVideo();
            }
        """) { _, error in
            if let error = error {
                print("YouTube: Toggle error: \(error)")
            }
        }
    }

    // MARK: - Coordinator

    class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        @Binding var isPlaying: Bool
        @Binding var currentTime: Double
        @Binding var duration: Double
        let onReady: (() -> Void)?
        let onStateChange: ((YouTubePlayerState) -> Void)?
        let onError: ((Int) -> Void)?
        weak var webView: WKWebView?
        private var timeUpdateTimer: Timer?

        init(isPlaying: Binding<Bool>, currentTime: Binding<Double>, duration: Binding<Double>, onReady: (() -> Void)?, onStateChange: ((YouTubePlayerState) -> Void)?, onError: ((Int) -> Void)?) {
            _isPlaying = isPlaying
            _currentTime = currentTime
            _duration = duration
            self.onReady = onReady
            self.onStateChange = onStateChange
            self.onError = onError
            super.init()
        }

        deinit {
            timeUpdateTimer?.invalidate()
        }

        var currentVideoId: String?

        func loadPlayer(in webView: WKWebView, videoId: String) {
            guard videoId.utf8.count == 11,
                  videoId.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil,
                  let bundleID = Bundle.main.bundleIdentifier?.lowercased(),
                  let origin = URL(string: "https://" + bundleID) else {
                onError?(2)
                return
            }
            print("YouTube: Loading player for video: \(videoId)")

            let html = """
            <!DOCTYPE html>
            <html>
            <head>
                <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
                <style>
                    * { margin: 0; padding: 0; }
                    html, body { width: 100%; height: 100%; background: #000; overflow: hidden; }
                    #player { width: 100%; height: 100%; }
                </style>
            </head>
            <body>
                <div id="player"></div>
                <script src="https://www.youtube.com/iframe_api"></script>
                <script>
                    var player;

                    function onYouTubeIframeAPIReady() {
                        player = new YT.Player('player', {
                            videoId: '\(videoId)',
                            playerVars: {
                                'playsinline': 1,
                                'autoplay': 1,
                                'controls': 1,
                                'rel': 0,
                                'origin': window.location.origin,
                                'fs': 1,
                                'enablejsapi': 1
                            },
                            events: {
                                'onReady': onPlayerReady,
                                'onStateChange': onPlayerStateChange,
                                'onError': onPlayerError
                            }
                        });
                    }

                    function onPlayerReady(event) {
                        console.log('Player ready');
                        window.webkit.messageHandlers.playerReady.postMessage(true);

                        // Get duration
                        var duration = player.getDuration();
                        window.webkit.messageHandlers.playerDuration.postMessage(duration);

                        // Start time updates
                        setInterval(function() {
                            if (player && player.getCurrentTime) {
                                var time = player.getCurrentTime();
                                window.webkit.messageHandlers.playerTimeUpdate.postMessage(time);
                            }
                        }, 500);

                        // Auto-play
                        event.target.playVideo();
                    }

                    function onPlayerStateChange(event) {
                        console.log('State changed: ' + event.data);
                        window.webkit.messageHandlers.playerStateChange.postMessage(event.data);

                        // Update duration when video loads
                        if (event.data === YT.PlayerState.PLAYING) {
                            var duration = player.getDuration();
                            window.webkit.messageHandlers.playerDuration.postMessage(duration);
                        }
                    }

                    function onPlayerError(event) {
                        console.log('Player error: ' + event.data);
                        window.webkit.messageHandlers.playerError.postMessage(event.data);
                    }
                </script>
            </body>
            </html>
            """

            webView.loadHTMLString(html, baseURL: origin)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            switch message.name {
            case "playerStateChange":
                if let stateValue = message.body as? Int,
                   let state = YouTubePlayerState(rawValue: stateValue) {
                    DispatchQueue.main.async {
                        self.isPlaying = (state == .playing)
                        self.onStateChange?(state)
                        print("YouTube: State = \(state)")
                    }
                }

            case "playerTimeUpdate":
                if let time = message.body as? Double {
                    DispatchQueue.main.async {
                        self.currentTime = time
                    }
                }

            case "playerReady":
                DispatchQueue.main.async {
                    self.onReady?()
                    print("YouTube: Player ready")
                }

            case "playerDuration":
                if let dur = message.body as? Double {
                    DispatchQueue.main.async {
                        self.duration = dur
                        print("YouTube: Duration = \(Int(dur))s")
                    }
                }

            case "playerError":
                if let errorCode = message.body as? Int {
                    DispatchQueue.main.async {
                        print("YouTube: Error code = \(errorCode)")
                        self.onError?(errorCode)
                    }
                }

            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            print("YouTube: WebView loaded")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            print("YouTube: WebView error: \(error)")
        }
    }
}

// MARK: - Player States

enum YouTubePlayerState: Int {
    case unstarted = -1
    case ended = 0
    case playing = 1
    case paused = 2
    case buffering = 3
    case cued = 5
}
