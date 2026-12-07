//
//  ContentView.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var viewModel = VideoPlayerViewModel()
    @State private var selectedTab = 5
    @State private var shouldRestorePlayback = false
    @State private var restoredState: PlaybackState?
    @State private var isVideoTabInitialized = true
    @State private var resumeState: PlaybackState?
    @State private var didPrepareLaunch = false
    /// The full player reopened from the mini player (takes over the session's live player).
    @State private var expandedAudio: ExpandedAudio?

    private var resumeTitle: String? {
        guard let state = resumeState else { return nil }
        if let item = MediaCatalogStore.shared.item(libraryID: state.identifier) { return item.title }
        if state.source == .audioFile { return PlaybackStateManager.shared.getAudioFile(from: state)?.title }
        return viewModel.videos.first { ($0.assetIdentifier ?? $0.id) == state.identifier }?.name
    }

    private var resumeAction: (() -> Void)? {
        guard let state = resumeState else { return nil }
        // Catalog mixes are offered by the mini player ("Pick up") and Recently Played; the
        // card stays for Photos and imported media, which those don't cover.
        if MomentsMediaIdentity.canonicalIdentifier(state.identifier).hasPrefix("catalog:") { return nil }
        return { resumeLastPlayback() }
    }

    var body: some View {
        // The Tab(value:) form is required for the mini player (tab bottom accessory).
        TabView(selection: $selectedTab) {
            Tab("Library", systemImage: "square.stack", value: 5) {
                SharedLibraryView(resumeTitle: resumeTitle,
                                  onResume: resumeAction,
                                  onSelect: cancelPendingRestoration)
            }

            Tab("Videos", systemImage: "video.fill", value: 2) {
                NavigationStack {
                    if isVideoTabInitialized {
                        VideoPlayerView(
                            viewModel: viewModel,
                            shouldRestorePlayback: $shouldRestorePlayback,
                            restoredState: $restoredState
                        )
                    } else {
                        VStack(spacing: 12) {
                            ProgressView()
                                .scaleEffect(1.2)
                            Text("Loading videos…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }

            Tab("Audio", systemImage: "headphones", value: 3) {
                AudioTabView(
                    shouldRestorePlayback: $shouldRestorePlayback,
                    restoredState: $restoredState
                )
            }

            Tab("Spotify", systemImage: "music.note.list", value: 6) {
                NavigationStack {
                    SpotifyLibraryView(beforePlayback: {
                        NowPlayingSession.shared.stop()
                        VideoPlayerManager.shared.stopCurrentPlayer()
                    })
                }
            }

            Tab("Video experiment", systemImage: "rectangle.stack", value: 4) {
                ZStack {
                    if selectedTab == 4 {
                        VideoExperimentTab(viewModel: viewModel)
                    }
                }
            }
        }
        .modifier(MiniPlayerAccessory(onExpand: {
            let session = NowPlayingSession.shared
            if session.isVideo, let item = session.file?.catalogItem {
                // The Library transfers the background request before opening the picture.
                // Pending seeks stay in memory until the video confirms its position.
                cancelPendingRestoration()
                selectedTab = 5
                MediaCatalogStore.shared.requestedPlaybackID = item.id
            } else if let file = session.file {
                expandedAudio = ExpandedAudio(file: file, allFiles: session.allFiles)
            }
        }, onPickUp: { item in
            cancelPendingRestoration()
            selectedTab = 5
            MediaCatalogStore.shared.requestedPlaybackID = item.id
        }))
        .statusBar(hidden: selectedTab == 4)
        .fullScreenCover(item: $expandedAudio) { expanded in
            AudioPlayerView(file: expanded.file, allFiles: expanded.allFiles,
                            onDismiss: { expandedAudio = nil },
                            onFileChange: { next in expandedAudio = ExpandedAudio(file: next, allFiles: expanded.allFiles) })
        }
        .onReceive(MediaCatalogStore.shared.$requestedPlaybackID) { id in
            // Siri / Shortcuts ask the Library to play a mix; bring the Library forward.
            if id != nil, selectedTab != 5 { selectedTab = 5 }
            // A full player opened from the mini player covers the Library: close it first,
            // then ask again once it has gone.
            if let id, expandedAudio != nil {
                expandedAudio = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    MediaCatalogStore.shared.requestedPlaybackID = nil
                    MediaCatalogStore.shared.requestedPlaybackID = id
                }
            }
        }
        .onChange(of: expandedAudio?.id) { _, id in
            NowPlayingSession.shared.rootPlayerPresented = id != nil
        }
        .onContinueUserActivity(CueHandoff.activityType) { activity in
            // Handoff from the Mac: same mix, same point (the handed-off position is saved as
            // the newest, so the player resumes there).
            guard let destination = CueHandoff.destination(of: activity) else { return }
            // Only mixes this iPhone's catalog has; otherwise leave whatever is playing alone.
            guard let item = MediaCatalogStore.shared.items.first(where: { $0.libraryID == destination.catalogID }) else { return }
            let session = NowPlayingSession.shared
            if CueHandoff.shared.openPlayers.contains(destination.catalogID) {
                // Already open in a player: it seeks.
                NotificationCenter.default.post(name: .cueHandoffSeek, object: nil,
                                                userInfo: ["libraryID": destination.catalogID, "time": destination.position])
            } else if session.file?.catalogItem?.hasSameContent(as: item) == true {
                // Playing in the mini player: keep it and jump.
                session.seek(to: destination.position)
            } else {
                // Stop first: stopping saves this phone's old position under the same key.
                session.stop()
                BookmarkManager.shared.savePlaybackProgress(videoIdentifier: destination.catalogID, timestamp: destination.position)
                cancelPendingRestoration()
                selectedTab = 5
                MediaCatalogStore.shared.requestedPlaybackID = item.id
            }
        }
        .onOpenURL { url in
            guard url.scheme == "cue", url.host == "library", !url.lastPathComponent.isEmpty else { return }
            cancelPendingRestoration()
            selectedTab = 5
            MediaCatalogStore.shared.requestedPlaybackID = url.lastPathComponent
        }
        .task {
            MomentsSyncClient.shared.start()
            await MediaCatalogStore.shared.start()
            #if DEBUG && targetEnvironment(simulator)
            // CUE_MINIPLAYER_REOPEN_AFTER=<seconds>: reopen the full player from the mini player.
            if let after = ProcessInfo.processInfo.environment["CUE_MINIPLAYER_REOPEN_AFTER"].flatMap(Double.init) {
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(after))
                    let session = NowPlayingSession.shared
                    if let file = session.file { expandedAudio = ExpandedAudio(file: file, allFiles: session.allFiles) }
                }
            }
            // CUE_QUEUE_NEXT=<catalog id>: put a mix in Up Next (queue UI checks).
            if let id = ProcessInfo.processInfo.environment["CUE_QUEUE_NEXT"],
               let item = MediaCatalogStore.shared.items.first(where: { $0.id == id }) {
                NowPlayingSession.shared.enqueue(item.audioFile, next: false)
            }
            if let id = ProcessInfo.processInfo.environment["CUE_MEDIA_PRESENT"] {
                // CUE_SEED_NAMED_MOMENTS="30=Intro,95=the Moby drop": named moments on that mix
                // (tracklist checks).
                if let seed = ProcessInfo.processInfo.environment["CUE_SEED_NAMED_MOMENTS"] {
                    let bookmarks = BookmarkManager.shared
                    for pair in seed.split(separator: ",") {
                        let parts = pair.split(separator: "=", maxSplits: 1)
                        guard parts.count == 2, let seconds = Double(parts[0]) else { continue }
                        bookmarks.addBookmark(videoIdentifier: "catalog:\(id)", timestamp: seconds)
                        if let moment = bookmarks.bookmarks(for: "catalog:\(id)").first(where: { $0.timestamp == seconds }) {
                            bookmarks.setName(String(parts[1]), for: moment)
                        }
                    }
                }
                selectedTab = 5
                MediaCatalogStore.shared.requestedPlaybackID = id
            }
            if ProcessInfo.processInfo.environment["CUE_EXPERIMENT_STYLE"] != nil {
                selectedTab = 4
            }
            await CatalogPlaybackProbe.runIfRequested()
            #endif
        }
        .onAppear {
            prepareLastPlaybackState()
        }
        .onChange(of: scenePhase) { _, phase in
            MomentsSyncClient.shared.setActive(phase == .active)
            // Leaving the app is when a resume position is most useful to the other device.
            if phase == .background {
                PlaybackStateManager.shared.saveImmediately()
                ListeningLog.shared.save()
                // Without background audio iOS suspends almost at once; ask for time to finish.
                let task = BackgroundTaskToken()
                task.id = UIApplication.shared.beginBackgroundTask(withName: "Cue moments sync") { task.end() }
                Task {
                    await MomentsSyncClient.shared.syncBeforeSuspension()
                    task.end()
                }
            }
            if phase == .active {
                MomentsSyncClient.shared.start()
                CatalogLocalVideos.shared.refreshAvailability()
                Task { await MediaCatalogStore.shared.refresh() }
            }
        }
        .onChange(of: selectedTab) { _, newValue in
            handleTabSelection(newValue)
        }
    }

    private func prepareLastPlaybackState() {
        guard !didPrepareLaunch else { return }
        didPrepareLaunch = true
        #if DEBUG && targetEnvironment(simulator)
        // Explicit isolated test selection must not race a previously restored
        // player in another tab. Normal launches offer explicit continuation.
        let environment = ProcessInfo.processInfo.environment
        if environment["CUE_MEDIA_PRESENT"] != nil || environment["CUE_MEDIA_PROBE"] != nil
            || environment["CUE_EXPERIMENT_STYLE"] != nil { return }
        #endif
        guard let state = PlaybackStateManager.shared.getLastPlaybackState() else {
            print("No previous playback state to restore")
            return
        }

        guard state.source == .video || state.source == .audioFile else { return }
        // Opening Cue lands in its ready library. Keep the previous intent and
        // position available without presenting an old player over new content.
        resumeState = state
    }

    private func cancelPendingRestoration() {
        didPrepareLaunch = true
        shouldRestorePlayback = false
        restoredState = nil
        resumeState = nil
        MediaCatalogStore.shared.requestedPlaybackID = nil
    }

    private func handleTabSelection(_ tab: Int) {
        if let state = restoredState {
            let destination = state.source == .video ? 2 : state.source == .audioFile ? 3 : nil
            if tab != destination {
                shouldRestorePlayback = false
                restoredState = nil
            }
        }
        // Browsing another library supersedes both launch suggestions and old links.
        if tab != 5 {
            resumeState = nil
            MediaCatalogStore.shared.requestedPlaybackID = nil
        }
        if tab == 2 { isVideoTabInitialized = true }
    }

    private func resumeLastPlayback() {
        guard let state = resumeState else { return }
        cancelPendingRestoration()

        // Switch to appropriate tab
        switch state.source {
        case .soundcloud, .youtube:
            // Keep saved service playback intact while those tabs are hidden.
            return
        case .video:
            selectedTab = 2
            // Initialize video tab immediately when restoring to it
            // (onChange won't fire if initial value is already 2)
            isVideoTabInitialized = true
        case .audioFile:
            selectedTab = 3
        }

        // Set state for child views to restore
        restoredState = state
        shouldRestorePlayback = true
    }
}

#Preview {
    ContentView()
}

/// Ends a UIKit background task exactly once (on completion or expiry).
@MainActor
final class BackgroundTaskToken {
    var id: UIBackgroundTaskIdentifier = .invalid
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
