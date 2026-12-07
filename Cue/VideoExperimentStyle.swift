import SwiftUI

enum VideoExperimentStyle: String, CaseIterable, Identifiable {
    case musicExplorer
    case tiles
    case tiles2
    case ribbon
    case focus
    case stack
    case atlas
    case orbit
    case peek
    case filmstrip
    case glassRemote
    case chapters
    case moments
    case rows
    case original
    case blurred
    case glassSheet
    case expandedGlass
    case bookmarkGlass
    case sidebarGlass
    case sidebarTransport
    case fullscreenTimed
    case fullscreenClean

    var id: String { rawValue }
    var title: String {
        switch self {
        case .musicExplorer: "Music explorer"
        case .tiles: "Tiles"
        case .tiles2: "Tiles 2"
        case .ribbon: "Ribbon"
        case .focus: "Focus"
        case .stack: "Stack"
        case .atlas: "Atlas"
        case .orbit: "Orbit"
        case .peek: "Peek"
        case .filmstrip: "Filmstrip"
        case .glassRemote: "Glass remote"
        case .chapters: "Chapters"
        case .moments: "Moments"
        case .rows: "Timeline rows"
        case .original: "Original"
        case .blurred: "Blurred"
        case .glassSheet: "Glass sheet"
        case .expandedGlass: "Expanded glass"
        case .bookmarkGlass: "Bookmark glass"
        case .sidebarGlass: "Sidebar glass"
        case .sidebarTransport: "Sidebar transport"
        case .fullscreenTimed: "Fullscreen with times"
        case .fullscreenClean: "Fullscreen clean"
        }
    }

    static var newDesigns: [Self] { [.ribbon, .focus, .stack, .atlas, .orbit] }
    /// Patterns drawn from Mobbin's iOS streaming players (Netflix, Tubi, Apple TV,
    /// YouTube, MasterClass), reworked for hour-long mixes without visible times.
    static var mobbinDesigns: [Self] { [.peek, .filmstrip, .glassRemote, .chapters, .moments] }
    static var navigationDesigns: [Self] { newDesigns + mobbinDesigns }

    var inspiration: String? {
        switch self {
        case .peek: "Netflix, Disney+"
        case .filmstrip: "Tubi"
        case .glassRemote: "Apple TV"
        case .chapters: "YouTube, Lovi"
        case .moments: "MasterClass, HBO Max"
        case .musicExplorer: "400 player designs from Mobbin"
        default: nil
        }
    }
    static var earlierDesigns: [Self] {
        [.rows, .original, .blurred, .glassSheet, .expandedGlass, .bookmarkGlass,
         .sidebarGlass, .sidebarTransport, .fullscreenTimed, .fullscreenClean]
    }
    var usesPinnedPlayer: Bool { self == .musicExplorer || self == .tiles || self == .tiles2 || self == .rows || Self.navigationDesigns.contains(self) }
    var usesCompactChrome: Bool { self == .musicExplorer || self == .tiles || self == .tiles2 || Self.navigationDesigns.contains(self) }
}

struct VideoExperimentStyleSwitcher: View {
    @Binding var style: VideoExperimentStyle
    var compact = false

    var body: some View {
        Menu {
            choice(.musicExplorer)
            choice(.tiles)
            choice(.tiles2)
            Section("From Mobbin") {
                ForEach(VideoExperimentStyle.mobbinDesigns) { option in choice(option) }
            }
            Section("New designs") {
                ForEach(VideoExperimentStyle.newDesigns) { option in choice(option) }
            }
            Menu("Earlier designs") {
                ForEach(VideoExperimentStyle.earlierDesigns) { option in choice(option) }
            }
        } label: {
            HStack(spacing: 6) {
                if compact {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 18, weight: .regular))
                } else {
                    Text(style.title)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                }
            }
            .font(.subheadline)
            .padding(.horizontal, compact ? 0 : 12)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(compact ? Color.secondary : .accentColor)
        }
        .accessibilityLabel("Viewer design, \(style.title)")
        .accessibilityIdentifier("experiment.styleSwitcher")
    }

    private func choice(_ option: VideoExperimentStyle) -> some View {
        Button {
            style = option
        } label: {
            if style == option {
                Label(option.title, systemImage: "checkmark")
            } else {
                Text(option.title)
            }
            if let inspiration = option.inspiration {
                Text(inspiration)
            }
        }
        .accessibilityAddTraits(style == option ? .isSelected : [])
        .accessibilityIdentifier("experiment.design.\(option.rawValue)")
    }
}
