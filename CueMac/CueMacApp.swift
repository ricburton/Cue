//
//  CueMacApp.swift
//  CueMac
//

import AppKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

@main
struct CueMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @StateObject private var library = MacLibrary()
    @StateObject private var player = MacPlayer()
    @StateObject private var downloads = YouTubeDownloads()
    @State private var showMomentsBackup = false
    /// A Handoff that arrived before the library knew the mix (e.g. it launched the app).
    @State private var pendingHandoff: (catalogID: String, position: TimeInterval)?

    /// Opens a pending Handoff once the library has the mix (or seeks if it's already open).
    private func continueHandoff() {
        guard let destination = pendingHandoff, let mix = library.mix(withID: destination.catalogID) else { return }
        pendingHandoff = nil
        if player.mix?.id == mix.id {
            player.seek(to: destination.position)
            player.isMinimized = false
        } else {
            Task { await player.open(mix, at: destination.position, library: library) }
        }
    }

    var body: some Scene {
        Window("Cue", id: "main") {
            MacRootView(showMomentsBackup: $showMomentsBackup)
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(downloads)
                .frame(minWidth: 860, minHeight: 560)
                .sheet(isPresented: $showMomentsBackup) { MomentsSyncSettingsView() }
                .sheet(isPresented: $downloads.isPresented) {
                    YouTubeDownloadsView()
                        .environmentObject(downloads)
                        .environmentObject(library)
                        .environmentObject(player)
                }
                .task { downloads.start() }
                .onChange(of: downloads.localPaths) { _, _ in
                    Task { await library.refreshLinkDownloads() }
                }
                .task { MomentsSyncClient.shared.start() }
                .task { MacHeadphoneAudio.shared.start() }
                .onContinueUserActivity(CueHandoff.activityType) { activity in
                    // Handoff from the iPhone: open the same mix at the same point.
                    guard let destination = CueHandoff.destination(of: activity) else { return }
                    pendingHandoff = destination
                    continueHandoff()
                }
                .onChange(of: library.allMedia.count) { _, _ in continueHandoff() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    MomentsSyncClient.shared.start()
                    MacServerLibrary.shared.refreshCatalogIfStale()
                }
                #if DEBUG
                .task { await SynthDebug.autoplay(library: library, player: player) }
                .task {
                    // CUE_TRACKID_TEST=<path>@<seconds>: run one ShazamKit match and log it.
                    guard let spec = ProcessInfo.processInfo.environment["CUE_TRACKID_TEST"],
                          let at = spec.lastIndex(of: "@"), let seconds = Double(spec[spec.index(after: at)...]) else { return }
                    let outcome = await TrackIdentifier.identify(url: URL(fileURLWithPath: String(spec[..<at])), at: seconds)
                    Logger(subsystem: "Cue", category: "TrackID").info("Test outcome: \(String(describing: outcome), privacy: .public)")
                }
                #endif
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appSettings) {
                Button("Moments Backup…") { showMomentsBackup = true }
                Button("Sync Moments Now") { MomentsSyncClient.shared.syncNow() }
                    .keyboardShortcut("s", modifiers: [.command, .option])
            }
            CommandGroup(after: .newItem) {
                Button("Add Videos or Folder…") { library.showImporter = true }
                    .keyboardShortcut("o")
                Button("Download from Link…") { downloads.isPresented = true }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
                Divider()
                Button("Export Moments…") { MomentsExport.run(library: library) }
                    .disabled(BookmarkManager.shared.bookmarks.isEmpty)
            }
            PlaybackCommands(player: player, shortcutsEnabled: !downloads.isPresented && !showMomentsBackup && !player.isEditingText)
            if SynthEngine.shared != nil {
                // Its single-letter shortcuts must not steal typing (naming a moment, search while minimised).
                SynthCommands(hasMix: player.canShowVisualizations && !player.isMinimized && !player.isEditingText
                              && !downloads.isPresented && !showMomentsBackup)
            }
        }
    }
}

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    private var isSyncingBeforeQuit = false

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Give the final resume position and any unsent moments up to 3 s to reach the server.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ListeningLog.shared.save()
        guard MomentsSyncClient.shared.isConnected else { return .terminateNow }
        guard !isSyncingBeforeQuit else { return .terminateLater }
        isSyncingBeforeQuit = true
        NotificationCenter.default.post(name: .cueWillQuit, object: nil)
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await MomentsSyncClient.shared.syncBeforeSuspension() }
                group.addTask { try? await Task.sleep(for: .seconds(3)) }
                await group.next()
                group.cancelAll()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

extension Notification.Name {
    /// Posted before quitting so state (e.g. the playhead) is saved in time to sync.
    static let cueWillQuit = Notification.Name("CueWillQuit")
}

/// Plain-key shortcuts only exist while a mix is open, so they never steal typing in search.
struct PlaybackCommands: Commands {
    @ObservedObject var player: MacPlayer
    var shortcutsEnabled = true
    @AppStorage(MacPlayer.autoplayNextKey) private var autoplayNext = true
    @AppStorage("macShowMomentsPanel") private var showMomentsPanel = true
    @AppStorage(MacHeadphoneAudio.enabledKey) private var preferBuiltInMicrophone = true

    private func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> KeyboardShortcut? {
        // Only while the player is on screen: while browsing (minimised) they'd steal search typing.
        player.mix == nil || player.isMinimized || !shortcutsEnabled ? nil : KeyboardShortcut(key, modifiers: modifiers)
    }

    /// Evens out loudness between mixes (see SoundCheck).
    @AppStorage(SoundCheck.enabledKey) private var soundCheck = true

    var body: some Commands {
        CommandMenu("Playback") {
            Button(player.isPlaying ? "Pause" : "Play") { player.togglePlay() }
                .keyboardShortcut(key(.space))
            Divider()
            Button("Back 6 Minutes") { player.skip(by: -MacPlayer.skipInterval) }
                .keyboardShortcut(key(.leftArrow))
            Button("Forward 6 Minutes") { player.skip(by: MacPlayer.skipInterval) }
                .keyboardShortcut(key(.rightArrow))
            Button("Back 15 Seconds") { player.skip(by: -15) }
                .keyboardShortcut(key(.leftArrow, .shift))
            Button("Forward 15 Seconds") { player.skip(by: 15) }
                .keyboardShortcut(key(.rightArrow, .shift))
            Button(HighlightsMode.shared.isOn(for: player.mix?.id ?? "") ? "Stop Highlights" : "Play Highlights") { player.toggleHighlights() }
                .keyboardShortcut(key("h", [.shift]))
                .disabled(player.mix == nil)
            Button("What's This Track?") { player.identifyTrack() }
                .keyboardShortcut(key("i"))
                .disabled(player.mix == nil || player.isMinimized) // the result card lives in the player
            Menu("Sleep Timer") {
                if player.sleepTimer != nil {
                    Button("Turn Off Timer") { player.cancelSleepTimer() }
                    Divider()
                }
                ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in
                    Button(minutes < 60 ? "\(minutes) Minutes" : minutes == 60 ? "1 Hour" : "1½ Hours") { player.setSleepTimer(minutes: minutes) }
                }
                Button("End of This Track") { player.setSleepAtEndOfTrack() }
                Button("End of This Mix") { player.setSleepAtEndOfMix() }
            }
            .disabled(player.mix == nil)
            Divider()
            Toggle("Sound Check", isOn: $soundCheck)
                .onChange(of: soundCheck) { _, _ in player.refreshSoundCheck() }
            Toggle("Use Mac Microphone with Bluetooth Headphones", isOn: $preferBuiltInMicrophone)
                .help("While Cue is open, use the built-in microphone instead of the headset microphone. This changes the Mac’s input for all apps and keeps your headphone output selected.")
                .onChange(of: preferBuiltInMicrophone) { _, _ in MacHeadphoneAudio.shared.refresh() }
            Divider()
            Button(player.isOnMoment ? "Remove Moment" : "Save Moment") { player.toggleMoment() }
                .keyboardShortcut(key("m"))
            Button("Previous Moment") { player.previousMoment() }
                .keyboardShortcut(key("["))
            Button("Next Moment") { player.nextMoment() }
                .keyboardShortcut(key("]"))
            Divider()
            Toggle("Play Next Mix Automatically", isOn: $autoplayNext)
            Button(showMomentsPanel ? "Hide Moments Panel" : "Show Moments Panel") { showMomentsPanel.toggle() }
                .keyboardShortcut("m", modifiers: [.command, .option])
                .disabled(player.mix == nil)
            Divider()
            Button("Back to Library") { closePlayer() }
                .keyboardShortcut(key(.escape))
                .disabled(player.mix == nil || player.isMinimized)
            Button("Stop Playback") { player.close() }
                .keyboardShortcut(player.mix == nil ? nil : KeyboardShortcut(".", modifiers: .command))
                .disabled(player.mix == nil)
        }
    }

    private func closePlayer() {
        if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        } else {
            // Keep the music going while browsing; Stop Playback (⌘.) ends it.
            player.isMinimized = true
        }
    }
}

/// File → Export Moments…: every saved moment as CSV (a readable backup that needs no server).
@MainActor
enum MomentsExport {
    static func csv(library: MacLibrary) -> String {
        func field(_ value: String) -> String {
            // A leading = + - @ would run as a formula in Numbers/Excel.
            let safe = ["=", "+", "-", "@"].contains(where: value.hasPrefix) ? "'" + value : value
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let dates = ISO8601DateFormatter()
        var lines = ["Mix,Time,Seconds,Saved,Media ID"]
        let rows = BookmarkManager.shared.bookmarks.map { moment in
            (title: library.mix(withID: moment.videoIdentifier)?.title ?? "", moment: moment)
        }.sorted { ($0.title, $0.moment.timestamp) < ($1.title, $1.moment.timestamp) }
        for row in rows {
            lines.append([field(row.title), formatClock(row.moment.timestamp), String(Int(row.moment.timestamp)),
                          dates.string(from: row.moment.createdAt), field(row.moment.videoIdentifier)].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func run(library: MacLibrary) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Cue Moments.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try csv(library: library).write(to: url, atomically: true, encoding: .utf8) }
        catch { NSAlert(error: error).runModal() }
    }
}
