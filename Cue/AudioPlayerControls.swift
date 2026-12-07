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
    let isBookmarked: Bool?
    let onToggleBookmark: (() -> Void)?

    private let backwardButtons: [(minutes: Int, chevrons: Int)] = [(15, 3), (10, 2), (5, 1)]
    private let forwardButtons: [(minutes: Int, chevrons: Int)] = [(5, 1), (10, 2), (15, 3)]

    init(
        isPlaying: Bool,
        onPlayPause: @escaping () -> Void,
        onSkipBackward: @escaping (Int) -> Void,
        onSkipForward: @escaping (Int) -> Void,
        isBookmarked: Bool? = nil,
        onToggleBookmark: (() -> Void)? = nil
    ) {
        self.isPlaying = isPlaying
        self.onPlayPause = onPlayPause
        self.onSkipBackward = onSkipBackward
        self.onSkipForward = onSkipForward
        self.isBookmarked = isBookmarked
        self.onToggleBookmark = onToggleBookmark
    }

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

            // Skip buttons row - clean symmetrical layout
            HStack(spacing: 8) {
                // Backward group
                HStack(spacing: 6) {
                    ForEach(backwardButtons, id: \.minutes) { button in
                        skipButton(minutes: button.minutes, chevrons: button.chevrons, forward: false)
                    }
                }

                if let isBookmarked, let onToggleBookmark {
                    MixShapeBookmarkButton(
                        isBookmarked: isBookmarked,
                        onToggleBookmark: onToggleBookmark
                    )
                } else {
                    Spacer()
                        .frame(width: 12)
                }

                // Forward group
                HStack(spacing: 6) {
                    ForEach(forwardButtons, id: \.minutes) { button in
                        skipButton(minutes: button.minutes, chevrons: button.chevrons, forward: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func skipButton(minutes: Int, chevrons: Int, forward: Bool) -> some View {
        Button(action: { forward ? onSkipForward(minutes) : onSkipBackward(minutes) }) {
            HStack(spacing: -4) {
                ForEach(0..<chevrons, id: \.self) { _ in
                    Image(systemName: forward ? "chevron.forward" : "chevron.backward")
                        .font(.system(size: 16, weight: .semibold))
                }
            }
            .foregroundStyle(
                LinearGradient(
                    gradient: Gradient(colors: [.white, .white.opacity(0.85)]),
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.ultraThinMaterial)

                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            LinearGradient(
                                gradient: Gradient(stops: [
                                    .init(color: Color.white.opacity(0.14), location: 0),
                                    .init(color: Color.white.opacity(0.06), location: 0.5),
                                    .init(color: Color.white.opacity(0.01), location: 1)
                                ]),
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )

                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                gradient: Gradient(stops: [
                                    .init(color: Color.white.opacity(0.4), location: 0),
                                    .init(color: Color.white.opacity(0.1), location: 0.5),
                                    .init(color: Color.white.opacity(0.03), location: 1)
                                ]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.75
                        )
                }
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(forward ? "Skip forward" : "Skip backward") \(minutes) minute\(minutes == 1 ? "" : "s")")
    }
}
