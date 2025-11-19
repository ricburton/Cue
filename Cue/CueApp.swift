//
//  CueApp.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI
import AVFoundation

@main
struct CueApp: App {
    init() {
        // Configure audio session for background playback
        configureAudioSession()
    }
    
    var body: some Scene {
        WindowGroup {
            ContentView()
                .onOpenURL { url in
                    // Handle SoundCloud OAuth callback
                    if url.scheme == "cue" && url.host == "soundcloud" {
                        Task {
                            await SoundCloudService.shared.handleCallback(url: url)
                        }
                    }
                }
        }
    }
    
    private func configureAudioSession() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            // Use .playback for background playback support
            // Remove .mixWithOthers to ensure background playback works correctly
            // .duckOthers will lower other audio when we're playing
            try audioSession.setCategory(
                .playback,
                mode: .moviePlayback,
                options: [.duckOthers, .allowAirPlay, .allowBluetooth, .allowBluetoothA2DP]
            )
            try audioSession.setActive(true, options: [])
            print("✅ Audio session configured for background playback: .playback + .duckOthers")
        } catch {
            print("❌ Failed to configure audio session: \(error)")
        }
    }
}
