//
//  AudioPlayerControls.swift
//  Cue
//
//  Refined audio player control buttons with Liquid Glass aesthetics
//

import SwiftUI

struct AudioPlayerControls: View {
    let isPlaying: Bool
    let onPlayPause: () -> Void
    let onSkipBackward: (Int) -> Void
    let onSkipForward: (Int) -> Void

    var body: some View {
        VStack(spacing: 16) {
            // Play/Pause button - prominent central control
            LiquidGlassButton(
                action: onPlayPause,
                icon: isPlaying ? "pause.fill" : "play.fill",
                size: 72,
                cornerRadius: 22,
                isPrimary: true,
                isFullWidth: true
            )
            .padding(.horizontal, 16)

            // Skip buttons row - clean symmetrical layout
            HStack(spacing: 8) {
                // Backward group
                HStack(spacing: 6) {
                    skipButton(minutes: 15, forward: false)
                    skipButton(minutes: 5, forward: false)
                    skipButton(minutes: 1, forward: false)
                }

                Spacer()
                    .frame(width: 12)

                // Forward group
                HStack(spacing: 6) {
                    skipButton(minutes: 1, forward: true)
                    skipButton(minutes: 5, forward: true)
                    skipButton(minutes: 15, forward: true)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private func skipButton(minutes: Int, forward: Bool) -> some View {
        LiquidGlassButton(
            action: { forward ? onSkipForward(minutes) : onSkipBackward(minutes) },
            icon: forward ? "chevron.forward" : "chevron.backward",
            text: "\(minutes)",
            size: 48,
            cornerRadius: 14
        )
        .frame(maxWidth: .infinity)
    }
}
