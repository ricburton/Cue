//
//  ContentView.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = VideoPlayerViewModel()
    @State private var selectedTab = 0 // 0 = SoundCloud, 1 = YouTube, 2 = Videos, 3 = Audio, 4 = App Store Connect
    @State private var shouldRestorePlayback = false
    @State private var restoredState: PlaybackState?
    @State private var isVideoTabInitialized = false

    var body: some View {
        TabView(selection: $selectedTab) {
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
                    Label("Videos", systemImage: "video.fill")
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

            // App Store Connect Tab
            AppStoreConnectTabView()
                .tabItem {
                    Label("App Store", systemImage: "app.badge.checkmark")
                }
                .tag(4)
        }
        .onAppear {
            restoreLastPlaybackState()
        }
        .onChange(of: selectedTab) { _, newValue in
            print("📱 ContentView: Tab changed to \(newValue)")
            if newValue == 2 {
                print("📱 ContentView: Videos tab selected, initializing...")
                isVideoTabInitialized = true
            }
        }
    }

    private func restoreLastPlaybackState() {
        guard let state = PlaybackStateManager.shared.getLastPlaybackState() else {
            print("No previous playback state to restore")
            return
        }

        print("Restoring playback: \(state.source.rawValue) - \(state.identifier)")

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
