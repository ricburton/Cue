import SwiftUI
import AVKit
import os

/// Try 400 Mobbin-inspired player designs on the real, playing mix.
/// The dropdown groups designs by family; arrows and shuffle flip quickly.
struct MusicExplorerView: View {
    @Binding var style: VideoExperimentStyle
    let ctx: MusicPlayerContext
    let isLoading: Bool
    let loadingError: String?
    let onRetry: () -> Void
    let onChooseMix: () -> Void

    @AppStorage("musicExplorerDesign") private var designID = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @ObservedObject private var transfer = CatalogMediaTransfer.shared
    @ObservedObject private var localVideos = CatalogLocalVideos.shared

    private var design: MusicDesign { MusicDesignCatalog.design(designID) }
    private var count: Int { MusicDesignCatalog.all.count }

    var body: some View {
        ZStack(alignment: .top) {
            MusicDesignView(design: design, ctx: ctx)
                .id(design.id)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 1.03)),
                                                                   removal: .opacity))
                .allowsHitTesting(ctx.isReady)
            if isLoading || loadingError != nil {
                status
            }
            bar
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: designID)
        .sensoryFeedback(.selection, trigger: designID)
        .onAppear {
            #if DEBUG && targetEnvironment(simulator)
            if let raw = ProcessInfo.processInfo.environment["CUE_MUSIC_DESIGN"], let id = Int(raw) { designID = id }
            #endif
            designID = min(max(designID, 1), count)
            musicDesignLog.debug("Music explorer opened on design \(designID)")
        }
        .onChange(of: designID) { _, id in
            musicDesignLog.debug("Music design \(id): \(MusicDesignCatalog.design(id).name, privacy: .public)")
        }
        .accessibilityIdentifier("music.explorer")
    }

    private var bar: some View {
        HStack(spacing: 4) {
            barButton("chevron.left", label: "Choose another mix", action: onChooseMix)
            dropdown
            barButton("chevron.backward", label: "Previous design") { step(-1) }
            barButton("chevron.forward", label: "Next design") { step(1) }
            barButton("shuffle", label: "Random design") {
                var next = Int.random(in: 1...count)
                if next == designID { next = next % count + 1 }
                designID = next
            }
            VideoExperimentStyleSwitcher(style: $style, compact: true)
        }
        .padding(.horizontal, 6)
        .frame(height: 52)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .environment(\.colorScheme, design.palette.dark ? .dark : .light)
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    step(value.translation.width < 0 ? 1 : -1)
                }
        )
    }

    private var dropdown: some View {
        Menu {
            Section("\(design.id). \(design.name) — \(design.app)") {
                if let url = design.mobbinURL {
                    Button("Open reference on Mobbin", systemImage: "safari") { openURL(url) }
                }
            }
            Menu("Music players (1–100)", systemImage: "music.note") { familyMenus(group: 0) }
            Menu("Video & bookmarks (101–200)", systemImage: "bookmark") { familyMenus(group: 1) }
            Menu("Listening modes (201–300)", systemImage: "moon.zzz") { familyMenus(group: 2) }
            Menu("Browse & bookmarks (301–400)", systemImage: "rectangle.stack.badge.play") { familyMenus(group: 3) }
        } label: {
            dropdownLabel
        }
        .foregroundStyle(.primary)
        .accessibilityLabel("Design \(design.id) of \(count), \(design.name)")
        .accessibilityIdentifier("music.explorer.dropdown")
    }

    @ViewBuilder private func familyMenus(group index: Int) -> some View {
            ForEach(MusicDesignCatalog.families.filter { $0.designs[0].layout.group == index }, id: \.family) { group in
                Menu(group.family) {
                    ForEach(group.designs) { option in
                        Button {
                            designID = option.id
                        } label: {
                            if option.id == designID {
                                Label("\(option.id). \(option.name)", systemImage: "checkmark")
                            } else {
                                Text("\(option.id). \(option.name)")
                            }
                            Text(option.app)
                        }
                        .accessibilityIdentifier("music.design.option.\(option.id)")
                    }
                }
            }
    }

    private var dropdownLabel: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text("\(design.id)").monospacedDigit().foregroundStyle(.secondary)
                    Text(design.name).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                }
                .font(.subheadline.weight(.semibold))
                Text("\(design.layout.family) · \(design.app)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    private func barButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
    }

    private var status: some View {
        VStack(spacing: 12) {
            if let loadingError {
                Text(loadingError).multilineTextAlignment(.center)
                Button("Retry", action: onRetry).buttonStyle(.borderedProminent)
            } else {
                if let item = ctx.video.catalogItem, localVideos.state(for: item) == .checking {
                    ProgressView("Checking saved video…")
                } else if let item = ctx.video.catalogItem, let state = transfer.state(for: item),
                          state.phase == .saving, state.downloadedBytes > 0 {
                    ProgressView(value: state.progress) {
                        Text("Saving mix · \(Int(state.progress * 100))%")
                    }
                    .frame(maxWidth: 240)
                } else {
                    ProgressView("Loading mix…")
                }
            }
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ delta: Int) {
        designID = (designID - 1 + delta + count) % count + 1
    }
}
