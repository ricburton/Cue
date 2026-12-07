//
//  MiniPlayerView.swift
//  Cue
//
//  The now-playing bar above the tab bar (iOS 26 tab bottom accessory). While a mix keeps
//  playing after its full player closes it controls that mix (tap to reopen, heart saves a
//  moment). Otherwise it offers the most recently played catalog mix, like Apple Music.
//

import SwiftUI

struct MiniPlayerView: View {
    @ObservedObject private var session = NowPlayingSession.shared
    @ObservedObject private var highlights = HighlightsMode.shared
    @ObservedObject private var moments = BookmarkManager.shared
    @ObservedObject private var catalog = MediaCatalogStore.shared
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let onExpand: () -> Void
    /// Opens a catalog mix in the full player (it resumes at its saved position).
    let onPickUp: (CatalogMediaItem) -> Void

    /// The catalog mix played most recently on any device, if it isn't finished.
    private var pickUp: (item: CatalogMediaItem, position: TimeInterval)? {
        guard let latest = moments.latestCatalogProgress(),
              let item = catalog.items.first(where: { $0.libraryID == latest.identifier }),
              latest.position < item.duration - 10 else { return nil }
        return (item, latest.position)
    }

    var body: some View {
        if let file = session.file {
            nowPlaying(file)
        } else if let pickUp {
            Button { onPickUp(pickUp.item) } label: {
                HStack(spacing: 10) {
                    CatalogArtworkView(item: pickUp.item, refresh: 0)
                        .frame(width: 32, height: 32)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pickUp.item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if placement != .inline {
                            Text("Pick up at \(Self.clock(pickUp.position))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "play.fill").font(.title3).frame(width: 28)
                }
                .padding(.horizontal, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Pick up \(pickUp.item.title) at \(Self.clock(pickUp.position))")
        } else {
            HStack(spacing: 10) {
                Image(systemName: "music.note").foregroundStyle(.secondary)
                Text("Choose a mix to start listening").font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
                             : String(format: "%d:%02d", total / 60, total % 60)
    }

    @ViewBuilder
    private func nowPlaying(_ file: AudioFile) -> some View {
        Group {
            HStack(spacing: 12) {
                Button(action: onExpand) {
                    HStack(spacing: 10) {
                        artwork(for: file)
                            .frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            if placement != .inline {
                                Text(session.playbackError ?? [highlights.isOn(for: "audio_\(file.id)") ? "✨ Highlights" : nil,
                                      session.currentMoment.map { "♪ \($0)" }, remaining].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(file.title), now playing")
                .accessibilityHint("Opens the player")

                if placement != .inline {
                    Button { session.toggleMoment() } label: {
                        Image(systemName: session.isOnMoment ? "heart.fill" : "heart")
                            .foregroundStyle(session.isOnMoment ? .pink : .primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(session.isOnMoment ? "Remove moment" : "Save moment")
                    .sensoryFeedback(.success, trigger: session.momentToggles)
                }

                Button { session.togglePlay() } label: {
                    Image(systemName: session.playbackError != nil ? "arrow.clockwise" : session.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 28)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(session.playbackError != nil ? "Retry playback" : session.isPlaying ? "Pause" : "Play")
            }
            .padding(.horizontal, 14)
            .overlay(alignment: .bottom) {
                // A hairline of progress along the bottom edge.
                GeometryReader { proxy in
                    Capsule().fill(.pink)
                        .frame(width: proxy.size.width * session.progress, height: 2)
                }
                .frame(height: 2)
                .padding(.horizontal, 16)
                .opacity(placement == .inline ? 0 : 1)
            }
        }
    }

    private var remaining: String {
        let left = max(session.duration - session.currentTime, 0)
        let minutes = Int(left / 60)
        return minutes >= 60 ? (minutes % 60 == 0 ? "\(minutes / 60) h left" : "\(minutes / 60) h \(minutes % 60) min left") : "\(minutes) min left"
    }

    @ViewBuilder
    private func artwork(for file: AudioFile) -> some View {
        if let image = file.artwork {
            Image(uiImage: image).resizable().scaledToFill()
        } else if let item = file.catalogItem {
            CatalogArtworkView(item: item, refresh: 0)
        } else {
            ZStack {
                Color(uiColor: .tertiarySystemFill)
                Image(systemName: "waveform").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The bar above the tab bar. It is always present (like Apple Music): `isEnabled:` failed to
/// show it when playback began as the full player closed.
struct MiniPlayerAccessory: ViewModifier {
    let onExpand: () -> Void
    let onPickUp: (CatalogMediaItem) -> Void

    func body(content: Content) -> some View {
        content.tabViewBottomAccessory {
            MiniPlayerView(onExpand: onExpand, onPickUp: onPickUp)
        }
    }
}

/// What the root presents when the mini player is tapped.
struct ExpandedAudio: Identifiable {
    let file: AudioFile
    let allFiles: [AudioFile]
    var id: String { file.id }
}
