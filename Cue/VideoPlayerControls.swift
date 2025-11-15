//
//  VideoPlayerControls.swift
//  Cue
//
//  Video player control buttons component
//

import SwiftUI

struct VideoPlayerControls: View {
    let isPlaying: Bool
    let onPlayPause: () -> Void
    let onSkipForward: (Int) -> Void

    var body: some View {
        HStack(spacing: 16) {
            // Play/Pause button - primary
            LiquidGlassButton(
                action: onPlayPause,
                icon: isPlaying ? "pause.fill" : "play.fill",
                size: 72,
                cornerRadius: 20,
                isPrimary: true
            )

            // 1m button
            LiquidGlassButton(
                action: { onSkipForward(1) },
                icon: "forward.fill",
                text: "1m",
                size: 64,
                cornerRadius: 18
            )

            // 15m button
            LiquidGlassButton(
                action: { onSkipForward(15) },
                icon: "forward.fill",
                text: "15m",
                size: 64,
                cornerRadius: 18
            )

            // 30m button
            LiquidGlassButton(
                action: { onSkipForward(30) },
                icon: "forward.fill",
                text: "30m",
                size: 64,
                cornerRadius: 18
            )
        }
    }
}
