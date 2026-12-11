import AVFoundation
import SwiftUI

/// A silent loop for a visible tile. The caller controls which tiles receive a preview.
struct MutedVideoPreview: View {
    let url: URL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player: AVQueuePlayer?
    @State private var looper: AVPlayerLooper?

    private var activeURL: URL? {
        url.isFileURL && scenePhase == .active && !reduceMotion ? url : nil
    }

    var body: some View {
        PreviewLayer(player: player)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: activeURL) {
                stop()
                guard let localURL = activeURL else { return }
                let source = AVURLAsset(url: localURL)
                do {
                    guard let track = try await source.loadTracks(withMediaType: .video).first else { return }
                    let range = try await track.load(.timeRange)
                    let transform = try await track.load(.preferredTransform)
                    guard !Task.isCancelled, range.duration.seconds.isFinite, range.duration.seconds > 0 else { return }
                    let length = min(6, range.duration.seconds)
                    let offset = min(15, 0.1 * (range.duration.seconds - length))
                    let start = CMTimeAdd(range.start, CMTime(seconds: offset, preferredTimescale: 600))
                    let excerpt = CMTimeRange(start: start, duration: CMTime(seconds: length, preferredTimescale: 600))
                    let composition = AVMutableComposition()
                    guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return }
                    try video.insertTimeRange(excerpt, of: track, at: .zero)
                    video.preferredTransform = transform

                    let queue = AVQueuePlayer()
                    queue.isMuted = true
                    queue.allowsExternalPlayback = false
                    queue.preventsDisplaySleepDuringVideoPlayback = false
                    queue.audiovisualBackgroundPlaybackPolicy = .pauses
                    looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(asset: composition))
                    player = queue
                    queue.play()
                } catch {
                    // A thumbnail remains visible when the local media cannot be decoded.
                }
            }
            .onDisappear { stop() }
    }

    private func stop() {
        player?.pause()
        looper?.disableLooping()
        player?.removeAllItems()
        looper = nil
        player = nil
    }
}

private struct PreviewLayer: UIViewRepresentable {
    let player: AVPlayer?

    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.isUserInteractionEnabled = false
        surface.videoLayer.videoGravity = .resizeAspectFill
        return surface
    }

    func updateUIView(_ view: Surface, context: Context) {
        if view.videoLayer.player !== player { view.videoLayer.player = player }
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        view.videoLayer.player = nil
    }
}
