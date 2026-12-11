import SwiftUI
import AVKit
import Combine

/// One player for the entire scroll view. Previews never claim audio focus or write listening history.
@MainActor
final class MixPreview: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var current: String?
    private var request: Task<Void, Never>?
    private var desired: String?
    private var end: AnyCancellable?
    private var status: AnyCancellable?

    init() {
        player.isMuted = true
        player.volume = 0
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        player.actionAtItemEnd = .pause
    }

    func select(_ mix: Mix?) {
        guard desired != mix?.id else { return }
        stop()
        guard let mix else { return }
        desired = mix.id
        request = Task { [weak self] in
            do {
                // Flicking past a card should never start a stream.
                try await Task.sleep(for: .milliseconds(290))
                let url = try await LibraryDownloads.shared.playbackURL(for: mix)
                try Task.checkCancellation()
                guard let self, desired == mix.id else { return }
                let item = AVPlayerItem(url: url)
                item.preferredForwardBufferDuration = 2
                item.preferredPeakBitRate = 950_000
                item.forwardPlaybackEndTime = CMTime(seconds: 12, preferredTimescale: 600)
                end = NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
                    .receive(on: DispatchQueue.main).sink { [weak self, weak item] _ in
                        guard let self, let item, player.currentItem === item else { return }
                        player.seek(to: .zero)
                        player.play()
                    }
                player.replaceCurrentItem(with: item)
                status = player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)
                    .sink { [weak self, weak item] state in
                        guard let self, let item, player.currentItem === item, state == .playing else { return }
                        if current != mix.id { current = mix.id }
                    }
                player.play()
            } catch { /* Keep the cover and explicit playback button available. */ }
        }
    }

    func stop() {
        request?.cancel()
        request = nil
        desired = nil
        end = nil
        status = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        current = nil
    }
}

struct VideoMixCard: View {
    let mix: Mix
    @ObservedObject var preview: MixPreview
    let saved: Bool
    let pending: Bool
    let favorite: Bool
    let play: () -> Void
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: play) {
                Color.black.aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if preview.current == mix.id {
                            LibraryVideoSurface(player: preview.player)
                        } else {
                            MixCover(mix: mix, large: true).scaledToFill()
                        }
                    }
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 78)
                    }
                    .overlay(alignment: .bottomLeading) {
                        HStack {
                            Image(systemName: "play.fill")
                            Text(preview.current == mix.id ? "Play with sound" : "Play mix")
                            Spacer()
                            if let duration = mix.duration {
                                Text(Duration.seconds(duration).formatted(.time(pattern: .hourMinuteSecond)))
                                    .monospacedDigit()
                            }
                        }.foregroundStyle(.white).font(.subheadline.weight(.medium)).padding(14)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(mix.title)
            .accessibilityValue(preview.current == mix.id ? "Playing muted preview" : "Video")
            HStack(spacing: 6) {
                Button(action: play) {
                    Text(mix.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).accessibilityHidden(true)
                Button { LibraryCollection.shared.toggleFavorite(mix) } label: {
                    Image(systemName: favorite ? "heart.fill" : "heart").frame(width: 40, height: 44)
                }.buttonStyle(.borderless).accessibilityLabel(favorite ? "Remove from favorites" : "Add to favorites")
                DownloadButton(mix: mix, saved: saved, pending: pending)
            }
        }
        .contextMenu {
            Button("Add to playlist", systemImage: "text.badge.plus", action: add)
        }
    }
}
