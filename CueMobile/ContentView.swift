//
//  ContentView.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI

struct ContentView: View {
    @State private var selectedTab = 4
    @State private var videoRequest = 0
    @State private var showLibraryPlayer = false
    @State private var shouldRestorePlayback = false
    @State private var restoredState: PlaybackState?
    @State private var isVideoTabInitialized = false

    var body: some View {
        TabView(selection: $selectedTab) {
            OfflineLibraryView(expanded: $showLibraryPlayer, videoRequest: videoRequest, isActive: selectedTab == 4)
                .tabItem { Label("Music", systemImage: "music.note.list") }
                .tag(4)

            // SoundCloud Tab
            SoundCloudTabView(
                shouldRestorePlayback: $shouldRestorePlayback,
                restoredState: $restoredState
            )
                .tabItem {
                    Label("SoundCloud", systemImage: "waveform")
                }
                .tag(0)

            // YouTube Mixes Tab
            YouTubeTabView(
                shouldRestorePlayback: $shouldRestorePlayback,
                restoredState: $restoredState
            )
                .tabItem {
                    Label("YouTube", systemImage: "play.rectangle.fill")
                }
                .tag(1)

            // Videos Tab
            NavigationStack {
                if isVideoTabInitialized {
                    VideoPlayerView(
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
                .tag(2)
                .tabItem {
                    Label("Photos", systemImage: "photo.on.rectangle.angled")
                }

            // Audio Tab
            AudioTabView(
                shouldRestorePlayback: $shouldRestorePlayback,
                restoredState: $restoredState
            )
                .tabItem {
                    Label("Audio", systemImage: "headphones")
                }
                .tag(3)
        }
        .tint(Color("AccentColor"))
        .onReceive(NotificationCenter.default.publisher(for: .cueShowLibraryPlayer)) { _ in
            selectedTab = 4
            showLibraryPlayer = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .cueShowVideoMixes)) { _ in
            selectedTab = 4
            videoRequest += 1
        }
        .onOpenURL { url in
            if url.scheme == "cue", url.host == "library" {
                selectedTab = 4
                Task { await LibraryDownloads.shared.refresh() }
            }
        }
        .onAppear {
            // Start on Music after the library upgrade. Subsequent launches keep normal resume behavior.
            guard UserDefaults.standard.bool(forKey: "CueMusicHomeSeen") else {
                UserDefaults.standard.set(true, forKey: "CueMusicHomeSeen")
                return
            }
            restoreLastPlaybackState()
        }
        .onChange(of: selectedTab) { _, newValue in
            if newValue == 2 {
                isVideoTabInitialized = true
            }
        }
    }

    private func restoreLastPlaybackState() {
        guard UserDefaults.standard.string(forKey: "CueLastPlaybackSource") != CuePlaybackFocus.Source.library.rawValue else { return }
        guard let state = PlaybackStateManager.shared.getLastPlaybackState() else {
            return
        }


        // Switch to appropriate tab
        switch state.source {
        case .soundcloud:
            selectedTab = 0
        case .youtube:
            selectedTab = 1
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
