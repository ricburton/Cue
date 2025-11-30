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
    let onSkipBackward: (Int) -> Void
    let onSkipForward: (Int) -> Void

    var body: some View {
        VStack(spacing: 8) {
            // Skip buttons - 6 buttons: < 15, < 5, < 1, 1 >, 5 >, 15 >
            HStack(spacing: 6) {
                // < 15 (backward 15m)
                LiquidGlassButton(
                    action: { onSkipBackward(15) },
                    icon: "chevron.backward",
                    text: "15",
                    size: 52,
                    cornerRadius: 14
                )
                .frame(maxWidth: .infinity)

                // < 5 (backward 5m)
                LiquidGlassButton(
                    action: { onSkipBackward(5) },
                    icon: "chevron.backward",
                    text: "5",
                    size: 52,
                    cornerRadius: 14
                )
                .frame(maxWidth: .infinity)

                // < 1 (backward 1m)
                LiquidGlassButton(
                    action: { onSkipBackward(1) },
                    icon: "chevron.backward",
                    text: "1",
                    size: 52,
                    cornerRadius: 14
                )
                .frame(maxWidth: .infinity)

                // 1 > (forward 1m)
                LiquidGlassButton(
                    action: { onSkipForward(1) },
                    icon: "chevron.forward",
                    text: "1",
                    size: 52,
                    cornerRadius: 14
                )
                .frame(maxWidth: .infinity)

                // 5 > (forward 5m)
                LiquidGlassButton(
                    action: { onSkipForward(5) },
                    icon: "chevron.forward",
                    text: "5",
                    size: 52,
                    cornerRadius: 14
                )
                .frame(maxWidth: .infinity)

                // 15 > (forward 15m)
                LiquidGlassButton(
                    action: { onSkipForward(15) },
                    icon: "chevron.forward",
                    text: "15",
                    size: 52,
                    cornerRadius: 14
                )
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 12)

            // Play/Pause button - large rounded, aligned with skip buttons
            LiquidGlassButton(
                action: onPlayPause,
                icon: isPlaying ? "pause.fill" : "play.fill",
                size: 60,
                cornerRadius: 16,
                isPrimary: true,
                isFullWidth: true
            )
            .padding(.horizontal, 12)
        }
    }
}