import SwiftUI
import AVKit
import os

let musicDesignLog = Logger(subsystem: "com.cue.app", category: "MusicExplorer")

// MARK: - Playback context

/// Everything a music design needs from the real player. Every design commits
/// through these callbacks, so all 100 share playback, seeking and hearts.
struct MusicPlayerContext {
    let video: VideoItem
    let player: AVPlayer?
    let duration: TimeInterval
    let currentTime: TimeInterval
    let isPlaying: Bool
    let isReady: Bool
    let bookmarks: [VideoBookmark]
    let isBookmarked: Bool
    let onSeek: (TimeInterval) -> Void
    let onPlayPause: () -> Void
    let onToggleBookmark: () -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void
    /// Every imported mix, for designs that include a mix selector.
    var library: [VideoItem] = []
    var onSelectVideo: (VideoItem) -> Void = { _ in }

    /// Saved moments for any mix in the library (the shared bookmark store).
    func hearts(for other: VideoItem) -> [VideoBookmark] {
        BookmarkManager.shared.bookmarks(for: other.assetIdentifier ?? other.id).sorted { $0.timestamp < $1.timestamp }
    }
    func isCurrent(_ other: VideoItem) -> Bool { other.id == video.id }
    var mixes: [VideoItem] { library.isEmpty ? [video] : library }
    private func key(_ item: VideoItem) -> String { item.assetIdentifier ?? item.id }

    /// Opens another mix (or seeks this one), resuming where it was left
    /// unless a moment is given. Positions persist per mix.
    func open(_ other: VideoItem, at time: TimeInterval? = nil) {
        BookmarkManager.shared.savePlaybackProgress(videoIdentifier: key(video), timestamp: currentTime)
        if isCurrent(other) {
            if let time { seek(time) }
            return
        }
        let target = time ?? BookmarkManager.shared.getPlaybackProgress(videoIdentifier: key(other))
        musicDesignLog.debug("Open mix \(other.name, privacy: .public) at \(target)")
        onSelectVideo(other)
        // The next player restores from the last saved state for its identifier.
        PlaybackStateManager.shared.saveVideoPlayback(assetIdentifier: key(other), position: target, isPlaying: true)
        PlaybackStateManager.shared.saveImmediately()
    }

    /// Listening progress for any mix: live for the current one, saved otherwise.
    func progress(of other: VideoItem) -> Double {
        if isCurrent(other) { return progress }
        guard other.duration > 0 else { return 0 }
        return min(max(BookmarkManager.shared.getPlaybackProgress(videoIdentifier: key(other)) / other.duration, 0), 1)
    }

    /// Every saved moment in the library, newest mix first.
    var allHearts: [(mix: VideoItem, heart: VideoBookmark)] {
        mixes.flatMap { mix in (isCurrent(mix) ? sortedHearts : hearts(for: mix)).map { (mix, $0) } }
    }
    func name(of other: VideoItem) -> String {
        let name = (other.name as NSString).deletingPathExtension
        return name.isEmpty ? "Untitled mix" : name
    }

    /// Five-minute "tracks" make a long mix navigable like an album.
    var timeline: VideoExperimentTimeline { VideoExperimentTimeline(duration: duration, sectionDuration: 300) }
    var trackCount: Int { max(1, timeline.sections.count) }
    var trackIndex: Int { timeline.sectionIndex(at: currentTime) ?? 0 }
    var progress: Double { duration > 0 ? min(max(currentTime / duration, 0), 1) : 0 }
    var sortedHearts: [VideoBookmark] { bookmarks.sorted { $0.timestamp < $1.timestamp } }

    var title: String {
        let name = (video.name as NSString).deletingPathExtension
        return name.isEmpty ? "Untitled mix" : name
    }
    var subtitle: String { "Track \(trackIndex + 1) of \(trackCount)" }

    func seek(_ time: TimeInterval) {
        guard isReady, time.isFinite, duration > 0 else { return }
        onSeek(min(max(time, 0), duration))
    }

    func seek(fraction: Double) { seek(fraction * duration) }

    /// Previous restarts the current track unless it has only just begun.
    func skipTrack(_ delta: Int) {
        let sections = timeline.sections
        guard !sections.isEmpty else { return }
        let current = sections[trackIndex]
        if delta < 0, currentTime - current.start > 4 {
            seek(current.start)
            return
        }
        let target = min(max(trackIndex + delta, 0), sections.count - 1)
        musicDesignLog.debug("Skip track \(delta) → \(target)")
        seek(sections[target].start)
    }

    func jumpHeart(forward: Bool) {
        let hearts = sortedHearts
        let target = forward
            ? hearts.first { $0.timestamp > currentTime + 1 }
            : hearts.last { $0.timestamp < currentTime - 3 }
        if let target { seek(target.timestamp) }
    }

    /// Track index of a saved moment.
    func track(of heart: VideoBookmark) -> Int { timeline.sectionIndex(at: heart.timestamp) ?? 0 }
    /// The saved moment the playhead is currently on or just past.
    var currentHeart: VideoBookmark? {
        sortedHearts.last { $0.timestamp <= currentTime + 1 && currentTime - $0.timestamp < 30 }
    }

    var hasPreviousHeart: Bool { sortedHearts.contains { $0.timestamp < currentTime - 3 } }
    var hasNextHeart: Bool { sortedHearts.contains { $0.timestamp > currentTime + 1 } }
}

// MARK: - Style vocabulary

struct MusicPalette {
    let background: [Color]
    let text: Color
    let dim: Color
    let accent: Color
    let surface: Color
    let dark: Bool

    static func hex(_ value: UInt32, _ alpha: Double = 1) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255, opacity: alpha)
    }

    private static func make(_ bg: [UInt32], text: UInt32, accent: UInt32, surface: UInt32, dark: Bool) -> MusicPalette {
        MusicPalette(background: bg.map { hex($0) }, text: hex(text), dim: hex(text, 0.55),
                     accent: hex(accent), surface: hex(surface), dark: dark)
    }

    static let midnight = make([0x0B0B10, 0x1A1A24], text: 0xFFFFFF, accent: 0xFFFFFF, surface: 0x24242E, dark: true)
    static let graphite = make([0x1C1C1E, 0x2C2C2E], text: 0xF2F2F7, accent: 0x0A84FF, surface: 0x3A3A3C, dark: true)
    static let paper = make([0xFAF8F5, 0xEFEBE4], text: 0x111111, accent: 0x111111, surface: 0xFFFFFF, dark: false)
    static let cocoa = make([0x5A3520, 0x2A170D], text: 0xFFF4EA, accent: 0xFFB36B, surface: 0x6E4630, dark: true)
    static let poolsuite = make([0xF6ECE4, 0xEBDDD2], text: 0x1D1B1A, accent: 0xE9A2B5, surface: 0xFFF8F2, dark: false)
    static let mint = make([0xCFEFE6, 0xA9DCCF], text: 0x10302A, accent: 0x14866D, surface: 0xE9F8F3, dark: false)
    static let spotify = make([0x3A2230, 0x121212], text: 0xFFFFFF, accent: 0x1ED760, surface: 0x282828, dark: true)
    static let soundcloud = make([0x1A1A1A, 0x0D0D0D], text: 0xFFFFFF, accent: 0xFF5500, surface: 0x2A2A2A, dark: true)
    static let calmNavy = make([0x14254A, 0x0A1428], text: 0xFFFFFF, accent: 0x7FB2FF, surface: 0x1F3566, dark: true)
    static let moonly = make([0x3B1E5A, 0x1A0D2E], text: 0xFFFFFF, accent: 0x9BE3B0, surface: 0x4A2B6E, dark: true)
    static let opal = make([0x5360C9, 0x2E3890], text: 0xFFFFFF, accent: 0xFF7A59, surface: 0x2A3280, dark: true)
    static let weverse = make([0xC4620F, 0x8A4208], text: 0xFFFFFF, accent: 0xFFFFFF, surface: 0xD9772A, dark: true)
    static let kids = make([0x5B2A86, 0x3A1760], text: 0xFFFFFF, accent: 0x2BE08A, surface: 0x6B3A9A, dark: true)
    static let forest = make([0x0E3B3A, 0x2F8C7A], text: 0xFFFFFF, accent: 0xB8F2E6, surface: 0x1F5C57, dark: true)
    static let desert = make([0x8A5A3C, 0x3E271A], text: 0xFFF7EE, accent: 0xFFD9B0, surface: 0x9C6B4C, dark: true)
    static let neon = make([0x0A0014, 0x1B0033], text: 0xFFFFFF, accent: 0xFF2BD6, surface: 0x2A0F45, dark: true)
    static let acid = make([0x050505, 0x111111], text: 0xE9FF3B, accent: 0xE9FF3B, surface: 0x1A1A1A, dark: true)
    static let sunset = make([0xFF5F6D, 0xFFC371], text: 0xFFFFFF, accent: 0x2B0A3D, surface: 0xFF8A65, dark: true)
    static let ocean = make([0x0F4C75, 0x1B262C], text: 0xFFFFFF, accent: 0x3FC1FF, surface: 0x1D5F8A, dark: true)
    static let cherry = make([0xFBF8FB, 0xF1ECF2], text: 0x1B1B2F, accent: 0xE05A5A, surface: 0xFFFFFF, dark: false)
    static let cream = make([0xFFF6E5, 0xF6E7C8], text: 0x3A2A12, accent: 0xD9822B, surface: 0xFFFDF7, dark: false)
    static let tubi = make([0x2A0E61, 0x14052E], text: 0xFFFFFF, accent: 0xFFE400, surface: 0x3D1A85, dark: true)
    static let netflix = make([0x000000, 0x141414], text: 0xFFFFFF, accent: 0xE50914, surface: 0x222222, dark: true)
    static let hatch = make([0x1E2B4F, 0x0B1226], text: 0xE6ECFF, accent: 0x9FB4FF, surface: 0x2A3A66, dark: true)
    static let mauve = make([0x6E4B4F, 0x4A3134], text: 0xFFFFFF, accent: 0xFFFFFF, surface: 0x80595D, dark: true)
    static let terminal = make([0x000000, 0x020A02], text: 0x33FF66, accent: 0x33FF66, surface: 0x001A06, dark: true)
    static let ipod = make([0x2B2B2E, 0x0E0E10], text: 0x1A1A1A, accent: 0x0A84FF, surface: 0xE9E9EC, dark: true)
    static let lime = make([0x0A0A0A, 0x121212], text: 0xFFFFFF, accent: 0xD4F53C, surface: 0x1C1C1C, dark: true)
    static let pastel = make([0xFCEFF6, 0xE8F0FF], text: 0x1E1B3A, accent: 0x6C5CE7, surface: 0xFFFFFF, dark: false)
    static let blueprint = make([0x0033CC, 0x001A66], text: 0xFFFFFF, accent: 0x7FE7FF, surface: 0x1447E6, dark: true)
    static let podBlack = make([0x3A3A3E, 0x0E0E10], text: 0xFFFFFF, accent: 0x0A84FF, surface: 0x2A2A2C, dark: true)
    static let podRed = make([0x3A0A10, 0x12030A], text: 0xFFFFFF, accent: 0xFF375F, surface: 0xC8102E, dark: true)
    static let podBlue = make([0x0D2A44, 0x06121E], text: 0xFFFFFF, accent: 0x5AC8FA, surface: 0x5AA9E6, dark: true)
    static let podPink = make([0x3A1A2A, 0x140810], text: 0xFFFFFF, accent: 0xFF6FB5, surface: 0xF4A6C8, dark: true)
    static let shazam = make([0x1C1C1E, 0x000000], text: 0xFFFFFF, accent: 0xFF9F0A, surface: 0x2C2C2E, dark: true)
    static let hulu = make([0x0B1F24, 0x040C0F], text: 0xFFFFFF, accent: 0x1CE783, surface: 0x14323A, dark: true)
    /// White-on-black, keeping the design's accent where it has one.
    static func onBlack(accent: Color, fallback: Bool) -> MusicPalette {
        MusicPalette(background: [.black, .black], text: .white, dim: .white.opacity(0.55),
                     accent: fallback ? .white : accent, surface: Color(white: 0.12), dark: true)
    }

    static let disney = make([0x0E1B3D, 0x050A1C], text: 0xFFFFFF, accent: 0x3FD3FF, surface: 0x1B2A55, dark: true)
    static let hbo = make([0x0B0620, 0x050210], text: 0xFFFFFF, accent: 0x9B4DFF, surface: 0x1B1238, dark: true)
    static let youtube = make([0x0F0F0F, 0x000000], text: 0xFFFFFF, accent: 0xFF0033, surface: 0x272727, dark: true)
    static let paramount = make([0x001B4D, 0x000A1F], text: 0xFFFFFF, accent: 0x0064FF, surface: 0x0A2A66, dark: true)
    static let roku = make([0x1A0B2E, 0x0B0414], text: 0xFFFFFF, accent: 0xA45CFF, surface: 0x2A1548, dark: true)
    static let premier = make([0x37003C, 0x1A001D], text: 0xFFFFFF, accent: 0x00FF87, surface: 0x4B0B52, dark: true)
    static let f1 = make([0x15151E, 0x08080C], text: 0xFFFFFF, accent: 0xE10600, surface: 0x26262F, dark: true)
    static let snap = make([0x000000, 0x0A0A0A], text: 0xFFFFFF, accent: 0xFFFC00, surface: 0x1C1C1C, dark: true)
    static let shopee = make([0x1A0B08, 0x0A0403], text: 0xFFFFFF, accent: 0xEE4D2D, surface: 0x2B1611, dark: true)
    static let whatnot = make([0x0B0B0B, 0x000000], text: 0xFFFFFF, accent: 0xFFE100, surface: 0x1E1E1E, dark: true)
    static let xBlue = make([0x000000, 0x000000], text: 0xFFFFFF, accent: 0x1D9BF0, surface: 0x16181C, dark: true)
    static let pinterest = make([0xFFFFFF, 0xF4F4F4], text: 0x111111, accent: 0xE60023, surface: 0xEFEFEF, dark: false)
    static let strava = make([0xFFFFFF, 0xF7F7F7], text: 0x242428, accent: 0xFC4C02, surface: 0xF0F0F0, dark: false)
    static let linktree = make([0xF3F3F1, 0xE9E9E6], text: 0x1E2330, accent: 0x8129D9, surface: 0xFFFFFF, dark: false)
    static let uber = make([0xFFFFFF, 0xF6F6F6], text: 0x000000, accent: 0x06C167, surface: 0xEEEEEE, dark: false)
    static let weverseLight = make([0xFFFFFF, 0xF5F5F7], text: 0x111111, accent: 0xE4002B, surface: 0xF0F0F2, dark: false)
    static let klarna = make([0xFFFFFF, 0xF7F4F2], text: 0x17120F, accent: 0xE75B84, surface: 0xF3EFEC, dark: false)
    static let places = make([0xF1EEE8, 0xE8E3DA], text: 0x2A241C, accent: 0xC65A2E, surface: 0xFAF8F4, dark: false)
    static let ebay = make([0xFFFFFF, 0xF7F7F7], text: 0x191919, accent: 0x3665F3, surface: 0xF2F2F2, dark: false)
    static let imdb = make([0x121212, 0x000000], text: 0xFFFFFF, accent: 0xF5C518, surface: 0x1F1F1F, dark: true)
    static let komoot = make([0xF6F3EA, 0xECE7D8], text: 0x1F2410, accent: 0x5A7A1A, surface: 0xFFFFFF, dark: false)
    static let linkedin = make([0x000000, 0x0B0B0B], text: 0xFFFFFF, accent: 0x0A66C2, surface: 0x1D2226, dark: true)
    static let udemy = make([0xFFFFFF, 0xF7F9FA], text: 0x1C1D1F, accent: 0xA435F0, surface: 0xF2F3F5, dark: false)
    static let amazon = make([0xFFFFFF, 0xEAF4F6], text: 0x0F1111, accent: 0xFF9900, surface: 0xF3F3F3, dark: false)
    static let substack = make([0xFFFFFF, 0xF7F7F7], text: 0x1A1A1A, accent: 0xFF6719, surface: 0xF0F0F0, dark: false)
    static let fabric = make([0xFFFFFF, 0xF4F4F8], text: 0x18181B, accent: 0x4F46E5, surface: 0xEEEEF4, dark: false)
    static let googleTV = make([0x202124, 0x121212], text: 0xFFFFFF, accent: 0x81C995, surface: 0x303134, dark: true)
    static let googlePhotos = make([0xFFFFFF, 0xF8F9FA], text: 0x202124, accent: 0x1A73E8, surface: 0xF1F3F4, dark: false)
    static let blinkist = make([0xFFFFFF, 0xF4F7F9], text: 0x03314B, accent: 0x2CE080, surface: 0xEAF1F5, dark: false)

    static let amber = make([0x0A0600, 0x140B00], text: 0xFFB000, accent: 0xFFB000, surface: 0x1F1200, dark: true)
}

enum MusicType {
    case system, rounded, serif, mono, condensed, expanded, editorial, light

    var design: Font.Design {
        switch self {
        case .rounded: .rounded
        case .serif, .editorial: .serif
        case .mono: .monospaced
        default: .default
        }
    }
    var width: Font.Width {
        switch self {
        case .condensed: .compressed
        case .expanded: .expanded
        default: .standard
        }
    }
    var weight: Font.Weight {
        switch self {
        case .condensed, .editorial: .black
        case .light: .light
        case .mono: .medium
        default: .bold
        }
    }

    func font(_ size: CGFloat, weight override: Font.Weight? = nil) -> Font {
        .system(size: size, weight: override ?? weight, design: design).width(width)
    }
}

enum ArtShape: Equatable {
    case rounded(CGFloat)
    case circle
    case square
}

enum MusicBackground {
    case solid, gradient, blurredArt, mesh, video, stars, dotGrid
}

enum ScrubberStyle: CaseIterable {
    case line, thick, glass, waveform, dots, segments, dotMatrix, hairline
}

enum TransportStyle {
    case plain, circle, glass, outline, chunky, pill, neon
}

enum MusicLayout: String, CaseIterable {
    case classic, canvas, vinyl, turntable, clickWheel, retroPanel, waveform, bigType, orb, card
    case splitQueue, dotMatrix, deck, glassHUD, lyrics, stackList, terminal, island, sheet, sideRail
    // Video players and bookmarking
    case streamOverlay, previewScrub, filmstrip, keyMoments, savedMoments, clipEditor, bookmarkSheet
    case favoritesJournal, pinboard, saveCards, highlightRows, shortsFeed, editorTimeline, chapterList
    case lessonTabs, inlineNote, liveEvents, annotations, remotePad, photoViewer
    // Listening modes and surfaces
    case lockScreen, widgetStack, sleepTimer, focusTimer, workoutStats, liveChat, reactions, soundscapes
    case faders, playbackEffects, outputPicker, stories, streakCalendar, statsDashboard, carMode, watchFace
    case bigNumeral, breathing, bedside, marquee
    // Browse, play and bookmarks (mix selector + player + saved moments)
    case streamHome, top10Rail, pickerGrid, collectionDetail, showPage, swipeDeck, momentsMap, journeyTimeline
    case searchBrowse, recentsList, posterShelf, splitPane, heartsInbox, foldersBoard, bentoDashboard
    case spotlightHero, passport, queueSheet, filmRollPicker, channelGuide

    /// 0 = music players, 1 = video & bookmarks, 2 = listening modes, 3 = browse, play & bookmarks.
    var group: Int {
        let index = MusicLayout.allCases.firstIndex(of: self)!
        if index >= MusicLayout.allCases.firstIndex(of: .streamHome)! { return 3 }
        if index >= MusicLayout.allCases.firstIndex(of: .lockScreen)! { return 2 }
        if index >= MusicLayout.allCases.firstIndex(of: .streamOverlay)! { return 1 }
        return 0
    }
    var isVideoFamily: Bool { group == 1 }

    var family: String {
        switch self {
        case .classic: "Classic now playing"
        case .canvas: "Full-bleed canvas"
        case .vinyl: "Vinyl"
        case .turntable: "Turntable"
        case .clickWheel: "Click wheel"
        case .retroPanel: "Retro hardware"
        case .waveform: "Waveform"
        case .bigType: "Big type"
        case .orb: "Orb & rings"
        case .card: "Floating card"
        case .splitQueue: "Player + queue"
        case .dotMatrix: "Dot matrix"
        case .deck: "DJ deck"
        case .glassHUD: "Glass HUD"
        case .lyrics: "Lyrics scroll"
        case .stackList: "Stacked list"
        case .terminal: "Terminal"
        case .island: "Island"
        case .sheet: "Bottom sheet"
        case .sideRail: "Side rail"
        case .streamOverlay: "Streaming overlay"
        case .previewScrub: "Preview scrub"
        case .filmstrip: "Filmstrip"
        case .keyMoments: "Key moments"
        case .savedMoments: "Saved moments"
        case .clipEditor: "Clip a moment"
        case .bookmarkSheet: "Bookmark sheet"
        case .favoritesJournal: "Favourites journal"
        case .pinboard: "Pinboard"
        case .saveCards: "Save cards"
        case .highlightRows: "Highlight rows"
        case .shortsFeed: "Shorts feed"
        case .editorTimeline: "Editor timeline"
        case .chapterList: "Chapter list"
        case .lessonTabs: "Lesson tabs"
        case .inlineNote: "Inline note"
        case .liveEvents: "Live events"
        case .annotations: "Annotations"
        case .remotePad: "Remote trackpad"
        case .photoViewer: "Photo viewer"
        case .lockScreen: "Lock screen"
        case .widgetStack: "Home widgets"
        case .sleepTimer: "Sleep timer"
        case .focusTimer: "Focus timer"
        case .workoutStats: "Workout"
        case .liveChat: "Live chat"
        case .reactions: "Reactions"
        case .soundscapes: "Soundscapes"
        case .faders: "Faders"
        case .playbackEffects: "Playback effects"
        case .outputPicker: "Output picker"
        case .stories: "Stories"
        case .streakCalendar: "Listening streak"
        case .statsDashboard: "Listening stats"
        case .carMode: "Car mode"
        case .watchFace: "Watch face"
        case .bigNumeral: "Big numeral"
        case .breathing: "Breathing"
        case .bedside: "Bedside"
        case .marquee: "Marquee"
        case .streamHome: "Streaming home"
        case .top10Rail: "Top 10"
        case .pickerGrid: "Picker grid"
        case .collectionDetail: "Collection"
        case .showPage: "Show page"
        case .swipeDeck: "Swipe deck"
        case .momentsMap: "Moments map"
        case .journeyTimeline: "Journey"
        case .searchBrowse: "Search & browse"
        case .recentsList: "Recents"
        case .posterShelf: "Cover flow"
        case .splitPane: "Split pane"
        case .heartsInbox: "Hearts inbox"
        case .foldersBoard: "Folders"
        case .bentoDashboard: "Bento"
        case .spotlightHero: "Spotlight"
        case .passport: "Passport"
        case .queueSheet: "Up next"
        case .filmRollPicker: "Film roll"
        case .channelGuide: "Channel guide"
        }
    }
}

struct MusicDesign: Identifiable {
    let id: Int
    let name: String
    let app: String
    let screen: String
    let layout: MusicLayout
    let palette: MusicPalette
    let type: MusicType
    let art: ArtShape
    let background: MusicBackground
    let scrubber: ScrubberStyle
    let transport: TransportStyle

    var mobbinURL: URL? { URL(string: "https://mobbin.com/screens/\(screen)") }
}

// MARK: - Deterministic stylised levels

/// Stylised, repeatable bar heights per mix. These are decorative, not an
/// analysis of the audio.
nonisolated enum MusicLevels {
    static func seed(_ string: String) -> UInt64 {
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in string.utf8 { hash ^= UInt64(byte); hash &*= 1_099_511_628_211 }
        return hash
    }

    static func level(_ index: Int, seed: UInt64) -> Double {
        var x = seed ^ (UInt64(truncatingIfNeeded: index) &* 0x9E37_79B9_7F4A_7C15)
        x ^= x >> 33
        x &*= 0xFF51_AFD7_ED55_8CCD
        x ^= x >> 33
        let noise = Double(x % 1000) / 1000
        let swell = 0.5 + 0.5 * sin(Double(index) * 0.21) * cos(Double(index) * 0.057)
        return 0.16 + 0.84 * (0.5 * noise + 0.5 * swell)
    }
}

// MARK: - Artwork

/// The live music video is the artwork; before the player exists the saved
/// thumbnail stands in.
struct MusicArtwork: View {
    let ctx: MusicPlayerContext
    var shape: ArtShape = .rounded(16)
    var spinning = false
    var fit = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .clipShape(clip)
            .modifier(SpinModifier(active: spinning && ctx.isPlaying && !reduceMotion))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        if let player = ctx.player, ctx.isReady {
            if fit {
                CustomVideoPlayerView(player: player).background(Color.black)
            } else {
                VideoPreviewPlayerView(player: player).background(Color.black)
            }
        } else if let thumbnail = ctx.video.thumbnail {
            Image(uiImage: thumbnail).resizable().scaledToFill()
        } else if let item = ctx.video.catalogItem {
            CatalogArtworkView(item: item, refresh: 0)
        } else {
            ZStack { Color.black; Image(systemName: "music.note").font(.largeTitle).foregroundStyle(.white.opacity(0.4)) }
        }
    }

    private var clip: AnyShape {
        switch shape {
        case .rounded(let radius): AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        case .circle: AnyShape(Circle())
        case .square: AnyShape(Rectangle())
        }
    }
}

private struct SpinModifier: ViewModifier {
    let active: Bool
    @State private var start = Date()
    @State private var offset: Double = 0

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active)) { timeline in
            let angle = active ? offset + timeline.date.timeIntervalSince(start) * 200 : offset
            content.rotationEffect(.degrees(angle))
        }
        .onChange(of: active) { _, isActive in
            // Resume from where the record stopped instead of snapping back.
            if isActive { start = Date() } else { offset += Date().timeIntervalSince(start) * 200 }
        }
    }
}

// MARK: - Backdrop

struct MusicBackdrop: View {
    let ctx: MusicPlayerContext
    let style: MusicBackground
    let palette: MusicPalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            LinearGradient(colors: palette.background, startPoint: .top, endPoint: .bottom)
            switch style {
            case .solid:
                palette.background[0]
            case .gradient:
                EmptyView()
            case .blurredArt:
                if let player = ctx.player, ctx.isReady {
                    BlurredBackgroundVideoView(player: player)
                        .overlay(palette.background[0].opacity(0.35))
                } else if let image = ctx.video.thumbnail {
                    Image(uiImage: image).resizable().scaledToFill().blur(radius: 40)
                        .overlay(palette.background[0].opacity(0.35))
                } else if let item = ctx.video.catalogItem {
                    CatalogArtworkView(item: item, refresh: 0).blur(radius: 40)
                        .overlay(palette.background[0].opacity(0.35))
                }
            case .mesh:
                TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion || !ctx.isPlaying)) { timeline in
                    let t = Float(timeline.date.timeIntervalSinceReferenceDate)
                    let wobble: Float = reduceMotion ? 0 : 0.12
                    MeshGradient(width: 3, height: 3, points: [
                        [0, 0], [0.5, 0], [1, 0],
                        [0, 0.5], [0.5 + wobble * sin(t * 0.7), 0.5 + wobble * cos(t * 0.5)], [1, 0.5],
                        [0, 1], [0.5, 1], [1, 1]
                    ], colors: [
                        palette.background[0], palette.accent, palette.background[1],
                        palette.surface, palette.background[1], palette.accent.opacity(0.8),
                        palette.background[1], palette.background[0], palette.surface
                    ])
                }
            case .video:
                if let player = ctx.player, ctx.isReady {
                    VideoPreviewPlayerView(player: player)
                } else if let image = ctx.video.thumbnail {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if let item = ctx.video.catalogItem {
                    CatalogArtworkView(item: item, refresh: 0)
                }
                LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.25), .black.opacity(0.85)],
                               startPoint: .top, endPoint: .bottom)
            case .stars:
                StarField(color: palette.text, animate: ctx.isPlaying && !reduceMotion)
            case .dotGrid:
                Canvas { context, size in
                    let step: CGFloat = 7
                    var y: CGFloat = 0
                    while y < size.height {
                        var x: CGFloat = 0
                        while x < size.width {
                            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.6, height: 1.6)),
                                         with: .color(palette.text.opacity(0.08)))
                            x += step
                        }
                        y += step
                    }
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

private struct StarField: View {
    let color: Color
    let animate: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 10, paused: !animate)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                for i in 0..<90 {
                    let x = MusicLevels.level(i, seed: 7) * size.width
                    let y = MusicLevels.level(i + 400, seed: 11) * size.height
                    let twinkle = 0.25 + 0.5 * abs(sin(t * (0.5 + MusicLevels.level(i, seed: 3)) + Double(i)))
                    let r = 0.8 + MusicLevels.level(i, seed: 5) * 1.6
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)), with: .color(color.opacity(twinkle)))
                }
            }
        }
    }
}

// MARK: - Title

struct MusicTitle: View {
    let ctx: MusicPlayerContext
    let design: MusicDesign
    var size: CGFloat = 24
    var alignment: HorizontalAlignment = .leading
    var lines = 2
    /// Overrides the design palette where the title sits on its own surface.
    var palette: MusicPalette? = nil

    var body: some View {
        let palette = self.palette ?? design.palette
        VStack(alignment: alignment, spacing: 4) {
            Text(design.type == .mono ? ctx.title.uppercased() : ctx.title)
                .font(design.type.font(size))
                .lineLimit(lines)
                .minimumScaleFactor(0.6)
                .foregroundStyle(palette.text)
            Text(ctx.subtitle)
                .font(design.type.font(size * 0.55, weight: .medium))
                .foregroundStyle(palette.dim)
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Scrubber

struct MusicScrubber: View {
    let ctx: MusicPlayerContext
    let style: ScrubberStyle
    let palette: MusicPalette
    var height: CGFloat = 44
    @State private var dragFraction: Double?

    private var fraction: Double { dragFraction ?? ctx.progress }
    private var seed: UInt64 { MusicLevels.seed(ctx.video.imageSource.contentIdentifier) }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                track(width: width, height: geometry.size.height)
                hearts(width: width, height: geometry.size.height)
            }
            .frame(width: width, height: geometry.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard ctx.isReady, width > 0 else { return }
                        dragFraction = snapped(value.location.x / width, width: width)
                    }
                    .onEnded { _ in
                        if let dragFraction { ctx.seek(fraction: dragFraction) }
                        dragFraction = nil
                    }
            )
        }
        .frame(height: height)
        .sensoryFeedback(.impact(weight: .light), trigger: dragFraction == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mix position")
        .accessibilityValue("\(Int(ctx.progress * 100)) percent")
        .accessibilityAdjustableAction { direction in
            ctx.seek(ctx.currentTime + (direction == .increment ? 60 : -60))
        }
    }

    private func snapped(_ raw: Double, width: CGFloat) -> Double {
        let clamped = min(max(raw, 0), 1)
        guard ctx.duration > 0 else { return clamped }
        for heart in ctx.bookmarks {
            let f = heart.timestamp / ctx.duration
            if abs(f - clamped) * width < 12 { return f }
        }
        return clamped
    }

    @ViewBuilder private func track(width: CGFloat, height: CGFloat) -> some View {
        let f = CGFloat(fraction)
        let dragging = dragFraction != nil
        switch style {
        case .line:
            Capsule().fill(palette.dim.opacity(0.35)).frame(height: dragging ? 8 : 4)
            Capsule().fill(palette.accent).frame(width: max(0, width * f), height: dragging ? 8 : 4)
            Circle().fill(palette.accent).frame(width: dragging ? 22 : 12)
                .offset(x: width * f - (dragging ? 11 : 6))
        case .thick:
            RoundedRectangle(cornerRadius: 8).fill(palette.dim.opacity(0.25)).frame(height: min(height, 22))
            RoundedRectangle(cornerRadius: 8).fill(palette.accent).frame(width: max(8, width * f), height: min(height, 22))
        case .glass:
            Capsule().fill(.clear).frame(height: 30).glassEffect(.regular.interactive(), in: Capsule())
            Capsule().fill(palette.text.opacity(0.9)).frame(width: max(0, (width - 16) * f), height: 8).offset(x: 8)
        case .hairline:
            Rectangle().fill(palette.dim.opacity(0.4)).frame(height: 1)
            Rectangle().fill(palette.text).frame(width: max(0, width * f), height: 1.5)
            Rectangle().fill(palette.accent).frame(width: 2, height: dragging ? 26 : 16).offset(x: width * f - 1)
        case .waveform:
            let count = max(8, Int(width / 5))
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<count, id: \.self) { i in
                    Capsule()
                        .fill(Double(i) / Double(count) <= fraction ? palette.accent : palette.dim.opacity(0.35))
                        .frame(height: max(3, height * MusicLevels.level(i, seed: seed)))
                }
            }
            .frame(width: width, height: height)
        case .dots:
            let count = max(8, Int(width / 11))
            HStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { i in
                    Circle()
                        .fill(Double(i) / Double(count - 1) <= fraction ? palette.accent : palette.dim.opacity(0.3))
                        .frame(width: 6, height: 6)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: width)
        case .segments:
            let sections = ctx.timeline.sections
            HStack(spacing: 3) {
                ForEach(sections) { section in
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(palette.dim.opacity(0.3))
                            Capsule().fill(palette.accent)
                                .frame(width: g.size.width * (section.end <= (dragFraction.map { $0 * ctx.duration } ?? ctx.currentTime)
                                                              ? 1 : section.fraction(at: dragFraction.map { $0 * ctx.duration } ?? ctx.currentTime)))
                        }
                    }
                    .frame(width: max(2, (width - CGFloat(sections.count - 1) * 3) * CGFloat(section.duration / max(ctx.duration, 1))),
                           height: 6)
                }
            }
        case .dotMatrix:
            let columns = max(8, Int(width / 6))
            HStack(spacing: 0) {
                ForEach(0..<columns, id: \.self) { i in
                    let level = MusicLevels.level(i, seed: seed)
                    let rows = max(1, Int(level * 5))
                    VStack(spacing: 2) {
                        ForEach(0..<rows, id: \.self) { _ in
                            Circle()
                                .fill(Double(i) / Double(columns) <= fraction ? palette.text : palette.dim.opacity(0.35))
                                .frame(width: 3, height: 3)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(width: width, height: height)
        }
    }

    private func hearts(width: CGFloat, height: CGFloat) -> some View {
        ForEach(ctx.bookmarks) { heart in
            Image(systemName: "heart.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(palette.accent == palette.text ? Color.pink : palette.accent)
                .shadow(color: .black.opacity(0.35), radius: 1)
                .offset(x: width * CGFloat(ctx.duration > 0 ? heart.timestamp / ctx.duration : 0) - 5,
                        y: -min(height / 2, 16))
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Transport

struct MusicTransport: View {
    let ctx: MusicPlayerContext
    let style: TransportStyle
    let palette: MusicPalette
    var scale: CGFloat = 1

    var body: some View {
        HStack(spacing: 28 * scale) {
            button("backward.fill", size: 26, label: "Previous track") { ctx.skipTrack(-1) }
            playButton
            button("forward.fill", size: 26, label: "Next track") { ctx.skipTrack(1) }
        }
        .padding(.horizontal, style == .pill ? 26 * scale : 0)
        .padding(.vertical, style == .pill ? 10 * scale : 0)
        .background {
            if style == .pill { Capsule().fill(palette.surface.opacity(0.85)) }
        }
        .disabled(!ctx.isReady)
        .sensoryFeedback(.impact(weight: .medium), trigger: ctx.isPlaying)
    }

    private var playButton: some View {
        let symbol = ctx.isPlaying ? "pause.fill" : "play.fill"
        let side = 76 * scale
        return Button(action: ctx.onPlayPause) {
            Group {
                switch style {
                case .circle:
                    Image(systemName: symbol).font(.system(size: 30 * scale, weight: .bold))
                        .foregroundStyle(palette.background[0])
                        .frame(width: side, height: side)
                        .background(palette.text, in: Circle())
                case .glass:
                    Image(systemName: symbol).font(.system(size: 30 * scale, weight: .bold))
                        .frame(width: side, height: side)
                        .glassEffect(.regular.interactive(), in: Circle())
                case .outline:
                    Image(systemName: symbol).font(.system(size: 28 * scale, weight: .semibold))
                        .frame(width: side, height: side)
                        .overlay(Circle().strokeBorder(palette.text, lineWidth: 2))
                case .chunky:
                    Image(systemName: symbol).font(.system(size: 26 * scale, weight: .heavy))
                        .frame(width: side * 1.2, height: side * 0.8)
                        .background(palette.accent, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.text, lineWidth: 2))
                        .shadow(color: palette.text.opacity(0.9), radius: 0, x: 3, y: 3)
                case .neon:
                    Image(systemName: symbol).font(.system(size: 40 * scale, weight: .black))
                        .foregroundStyle(palette.accent)
                        .shadow(color: palette.accent, radius: 12)
                        .shadow(color: palette.accent.opacity(0.6), radius: 24)
                        .frame(width: side, height: side)
                case .plain, .pill:
                    Image(systemName: symbol).font(.system(size: 40 * scale, weight: .bold))
                        .frame(width: side * 0.8, height: side * 0.8)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text)
        .accessibilityLabel(ctx.isPlaying ? "Pause" : "Play")
    }

    private func button(_ symbol: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                switch style {
                case .glass:
                    Image(systemName: symbol).font(.system(size: size * 0.8 * scale, weight: .bold))
                        .frame(width: 56 * scale, height: 56 * scale)
                        .glassEffect(.regular.interactive(), in: Circle())
                case .outline:
                    Image(systemName: symbol).font(.system(size: size * 0.7 * scale, weight: .semibold))
                        .frame(width: 52 * scale, height: 52 * scale)
                        .overlay(Circle().strokeBorder(palette.dim, lineWidth: 1.5))
                case .chunky:
                    Image(systemName: symbol).font(.system(size: size * 0.7 * scale, weight: .heavy))
                        .frame(width: 60 * scale, height: 48 * scale)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.text, lineWidth: 2))
                        .shadow(color: palette.text.opacity(0.9), radius: 0, x: 3, y: 3)
                case .neon:
                    Image(systemName: symbol).font(.system(size: size * scale, weight: .black))
                        .foregroundStyle(palette.accent)
                        .shadow(color: palette.accent, radius: 8)
                        .frame(width: 48 * scale, height: 48 * scale)
                default:
                    Image(systemName: symbol).font(.system(size: size * scale, weight: .bold))
                        .frame(width: 48 * scale, height: 48 * scale)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text)
        .accessibilityLabel(label)
    }
}

// MARK: - Hearts row

struct MusicHeartControls: View {
    let ctx: MusicPlayerContext
    let palette: MusicPalette
    var spacing: CGFloat = 36

    var body: some View {
        HStack(spacing: spacing) {
            Button { ctx.jumpHeart(forward: false) } label: {
                Image(systemName: "backward.end.fill").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .disabled(!ctx.hasPreviousHeart)
            .opacity(ctx.hasPreviousHeart ? 1 : 0.3)
            .accessibilityLabel("Previous favourite")

            Button(action: ctx.onToggleBookmark) {
                Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(ctx.isBookmarked ? (palette.accent == palette.text ? Color.pink : palette.accent) : palette.text)
                    .symbolEffect(.bounce, value: ctx.isBookmarked)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(ctx.isBookmarked ? "Remove favourite" : "Favourite this moment")

            Button { ctx.jumpHeart(forward: true) } label: {
                Image(systemName: "forward.end.fill").font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .disabled(!ctx.hasNextHeart)
            .opacity(ctx.hasNextHeart ? 1 : 0.3)
            .accessibilityLabel("Next favourite")
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text)
        .disabled(!ctx.isReady)
        .sensoryFeedback(.success, trigger: ctx.isBookmarked)
    }
}

/// A frame from inside the mix, used for track lists and queues.
struct MusicTrackFrame: View {
    let ctx: MusicPlayerContext
    let section: VideoExperimentTimeline.Section

    var body: some View {
        VideoExperimentFrame(video: ctx.video, timestamp: min(section.start + 1, (section.start + section.end) / 2), contentMode: .fill)
    }
}
