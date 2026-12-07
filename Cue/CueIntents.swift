//
//  CueIntents.swift
//  Cue
//
//  Siri, Shortcuts, Spotlight and the Action button: "Continue listening in Cue" resumes the
//  mix paused in the background, or opens the most recently played catalog mix (from any
//  device) at its saved position. "Save a moment in Cue" hearts the current position.
//

import AppIntents
import Foundation

struct ContinueListeningIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Listening"
    static let description = IntentDescription("Resumes the mix you were last listening to, on any of your devices.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let session = NowPlayingSession.shared
        if let file = session.file {
            if !session.isPlaying { session.togglePlay() }
            return .result(dialog: "Playing \(file.title).")
        }
        guard let latest = BookmarkManager.shared.latestCatalogProgress(),
              let item = MediaCatalogStore.shared.items.first(where: { $0.libraryID == latest.identifier }) else {
            return .result(dialog: "There's nothing to continue yet. Choose a mix in Cue.")
        }
        // The Library presents it; the player resumes from the saved position.
        MediaCatalogStore.shared.requestedPlaybackID = item.id
        return .result(dialog: "Continuing \(item.title).")
    }
}

struct SaveMomentIntent: AppIntent {
    static let title: LocalizedStringResource = "Save a Moment"
    static let description = IntentDescription("Hearts the current point in the mix that's playing.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let session = NowPlayingSession.shared
        guard let file = session.file else {
            return .result(dialog: "Nothing is playing in the background in Cue.")
        }
        if !session.isOnMoment { session.toggleMoment() }
        return .result(dialog: "Saved a moment at \(MiniPlayerView.clock(session.currentTime)) in \(file.title).")
    }
}

struct CueShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueListeningIntent(),
                    phrases: ["Continue listening in \(.applicationName)",
                              "Resume my mix in \(.applicationName)",
                              "Play my last mix in \(.applicationName)"],
                    shortTitle: "Continue Listening",
                    systemImageName: "play.circle")
        AppShortcut(intent: SaveMomentIntent(),
                    phrases: ["Save a moment in \(.applicationName)",
                              "Heart this in \(.applicationName)"],
                    shortTitle: "Save a Moment",
                    systemImageName: "heart")
    }
}
