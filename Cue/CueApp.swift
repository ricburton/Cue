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
        }
    }
    
    private func configureAudioSession() {
        do {
            let audioSession = AVAudioSession.sharedInstance()
            // Use .playback without mixWithOthers to take audio focus
            // Add .duckOthers to lower other audio instead of stopping it completely
            try audioSession.setCategory(.playback, mode: .moviePlayback, options: [.duckOthers, .allowAirPlay, .allowBluetooth])
            try audioSession.setActive(true)
        } catch {
            print("Failed to configure audio session: \(error)")
        }
    }
}
