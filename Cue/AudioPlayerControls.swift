//
//  AudioPlayerControls.swift
//  Cue
//
//  Audio player control buttons
//

import SwiftUI

struct AudioPlayerControls: View {
    let isPlaying: Bool
    let onPlayPause: () -> Void
    let onSkipForward: (Int) -> Void

    var body: some View {
        HStack(spacing: 20) {
            // Play/Pause button - large and prominent
            LiquidGlassButton(
                action: onPlayPause,
                icon: isPlaying ? "pause.fill" : "play.fill",
                size: 80,
                cornerRadius: 24,
                isPrimary: true
            )

            // 1m button
            LiquidGlassButton(
                action: { onSkipForward(1) },
                icon: "forward.fill",
                text: "1m",
                size: 68,
                cornerRadius: 20
            )

            // 15m button
            LiquidGlassButton(
                action: { onSkipForward(15) },
                icon: "forward.fill",
                text: "15m",
                size: 68,
                cornerRadius: 20
            )

            // 30m button
            LiquidGlassButton(
                action: { onSkipForward(30) },
                icon: "forward.fill",
                text: "30m",
                size: 68,
                cornerRadius: 20
            )
        }
    }
}