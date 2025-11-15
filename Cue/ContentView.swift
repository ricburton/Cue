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

    var body: some View {
        TabView(selection: $selectedTab) {
            // SoundCloud Tab (now first)
            SoundCloudTabView()
                .tabItem {
                    Label("SoundCloud", systemImage: "waveform")
                }
                .tag(0)

            // Videos Tab (now second)
            NavigationStack {
                VideoPlayerView()
            }
                .tag(1)
                .tabItem {
                    Label("Videos", systemImage: "play.rectangle.fill")
                }
        }
    }
}

#Preview {
    ContentView()
}
