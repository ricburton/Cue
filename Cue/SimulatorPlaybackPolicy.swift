import AVFoundation
import WebKit

#if targetEnvironment(simulator)
/// Simulator playback stays silent even when existing controls request sound.
/// Physical-device builds use AVPlayer directly below.
final class CuePlaybackPlayer: AVPlayer {
    nonisolated override init() {
        super.init()
        enforceSilence()
    }

    nonisolated override init(url: URL) {
        super.init(url: url)
        enforceSilence()
    }

    nonisolated override init(playerItem item: AVPlayerItem?) {
        super.init(playerItem: item)
        enforceSilence()
    }

    nonisolated override var isMuted: Bool {
        get { super.isMuted }
        set { super.isMuted = true }
    }

    nonisolated override var volume: Float {
        get { super.volume }
        set { super.volume = 0 }
    }

    nonisolated override func play() {
        enforceSilence()
        super.play()
    }

    nonisolated override func playImmediately(atRate rate: Float) {
        enforceSilence()
        super.playImmediately(atRate: rate)
    }

    nonisolated override func replaceCurrentItem(with item: AVPlayerItem?) {
        enforceSilence()
        super.replaceCurrentItem(with: item)
        enforceSilence()
    }

    nonisolated private func enforceSilence() {
        super.isMuted = true
        super.volume = 0
    }
}
#else
typealias CuePlaybackPlayer = AVPlayer
#endif

@MainActor
enum SimulatorPlaybackPolicy {
    /// WebKit has no public per-view audio-output mute on iOS. Suspension is the
    /// supported boundary that also prevents iframe/user controls from resuming.
    /// Native mixes keep advancing silently; embedded services are suspended only
    /// in Simulator builds, including across subsequent page navigations.
    static func loadHTML(_ html: String, baseURL: URL?, in webView: WKWebView) {
        #if targetEnvironment(simulator)
        webView.setAllMediaPlaybackSuspended(true) { [weak webView] in
            webView?.loadHTMLString(html, baseURL: baseURL)
        }
        #else
        webView.loadHTMLString(html, baseURL: baseURL)
        #endif
    }
}
