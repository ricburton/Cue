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
    @UIApplicationDelegateAdaptor(CatalogBackgroundDelegate.self) private var backgroundDelegate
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
            // Use .playback category for background audio and lock screen controls
            // NOTE: Do NOT use .mixWithOthers - it prevents becoming the "now playing" app
            // and lock screen controls won't appear
            try audioSession.setCategory(
                .playback,
                mode: .default,
                options: [.allowAirPlay, .allowBluetoothA2DP]
            )
            try audioSession.setActive(true, options: [])
            print("✅ Audio session configured: .playback for background audio with lock screen controls")
        } catch {
            print("❌ Failed to configure audio session: \(error)")
        }
    }
}
