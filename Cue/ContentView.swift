//
//  ContentView.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI

struct ContentView: View {
    @StateObject private var viewModel = VideoPlayerViewModel()
    @State private var selectedTab = 0 // 0 = SoundCloud, 1 = Videos
    @State private var shouldRestorePlayback = false
    @State private var restoredState: PlaybackState?

    var body: some View {
        TabView(selection: $selectedTab) {
            // SoundCloud Tab (now first)
            SoundCloudTabView(
                shouldRestorePlayback: $shouldRestorePlayback,
                restoredState: $restoredState
            )
                .tabItem {
                    Label("SoundCloud", systemImage: "waveform")
                }
                .tag(0)

            // Videos Tab (now second)
            NavigationStack {
                VideoPlayerView(
                    shouldRestorePlayback: $shouldRestorePlayback,
                    restoredState: $restoredState
                )
            }
                .tag(1)
                .tabItem {
                    Label("Videos", systemImage: "play.rectangle.fill")
                }
        }
        .onAppear {
            restoreLastPlaybackState()
        }
    }

    private func restoreLastPlaybackState() {
        guard let state = PlaybackStateManager.shared.getLastPlaybackState() else {
            print("📭 No previous playback state to restore")
            return
        }

        print("🎯 Restoring playback: \(state.source.rawValue) - \(state.identifier)")

        // Switch to appropriate tab
        switch state.source {
        case .soundcloud:
            selectedTab = 0
        case .video:
            selectedTab = 1
        }

        // Set state for child views to restore
        restoredState = state
        shouldRestorePlayback = true
    }
}

#Preview {
    ContentView()
}
