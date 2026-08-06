//
//  SimpleScrubberView.swift
//  Cue
//
//  Refined audio scrubber with Liquid Glass aesthetics
//

import SwiftUI

struct SimpleScrubberView: View {
    @Binding var currentTime: TimeInterval
    let duration: TimeInterval
    @Binding var isDragging: Bool
    let onSeek: (TimeInterval) -> Void

    @State private var thumbScale: CGFloat = 1.0

    var body: some View {
        VStack(spacing: 14) {
            // Scrubber track
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    // Background track with subtle glass effect
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.white.opacity(0.15))
                        .frame(height: 10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5)
                        )

                    // Progress track with refined gradient
                    RoundedRectangle(cornerRadius: 5)
                        .fill(
                            LinearGradient(
                                gradient: Gradient(stops: [
                                    .init(color: Color.white.opacity(0.95), location: 0),
                                    .init(color: Color.white.opacity(0.75), location: 1)
                                ]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: duration > 0 ? geometry.size.width * CGFloat(currentTime / duration) : 0, height: 10)
                        .animation(isDragging ? nil : .easeOut(duration: 0.15), value: currentTime)

                    // Thumb with glass effect
                    ZStack {
                        // Outer glow
                        Circle()
                            .fill(Color.white.opacity(0.2))
                            .frame(width: 36, height: 36)
                            .blur(radius: 4)

                        // Main thumb
                        Circle()
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(stops: [
                                        .init(color: Color.white, location: 0),
                                        .init(color: Color.white.opacity(0.92), location: 0.5),
                                        .init(color: Color.white.opacity(0.85), location: 1)
                                    ]),
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 28, height: 28)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        LinearGradient(
                                            gradient: Gradient(colors: [
                                                Color.white.opacity(0.8),
                                                Color.white.opacity(0.3)
                                            ]),
                                            startPoint: .top,
                                            endPoint: .bottom
                                        ),
                                        lineWidth: 1
                                    )
                            )
                            .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 4)
                            .shadow(color: .black.opacity(0.15), radius: 2, x: 0, y: 1)
                    }
                    .scaleEffect(thumbScale)
                    .offset(x: duration > 0 ? geometry.size.width * CGFloat(currentTime / duration) - 14 : -14)
                    .animation(isDragging ? nil : .easeOut(duration: 0.15), value: currentTime)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if !isDragging {
                                    isDragging = true
                                    withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) {
                                        thumbScale = 1.15
                                    }
                                }
                                let newValue = max(0, min(1, Double(value.location.x / geometry.size.width)))
                                currentTime = newValue * duration
                            }
                            .onEnded { value in
                                let newValue = max(0, min(1, Double(value.location.x / geometry.size.width)))
                                currentTime = newValue * duration
                                onSeek(currentTime)
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) {
                                    thumbScale = 1.0
                                }
                                isDragging = false
                            }
                    )
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    let newValue = max(0, min(1, Double(location.x / geometry.size.width)))
                    currentTime = newValue * duration
                    onSeek(currentTime)
                }
            }
            .frame(height: 44)

            // Time labels - refined typography
            HStack {
                Text(formatTime(currentTime))
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.85))
                    .monospacedDigit()

                Spacer()

                Text("-" + formatTime(duration - currentTime))
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.6))
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .background(
            ZStack {
                // Deep glass layer
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.ultraThinMaterial)

                // Inner highlight
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            gradient: Gradient(stops: [
                                .init(color: Color.white.opacity(0.12), location: 0),
                                .init(color: Color.white.opacity(0.04), location: 0.5),
                                .init(color: Color.clear, location: 1)
                            ]),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                // Subtle border
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            gradient: Gradient(stops: [
                                .init(color: Color.white.opacity(0.35), location: 0),
                                .init(color: Color.white.opacity(0.1), location: 0.5),
                                .init(color: Color.white.opacity(0.05), location: 1)
                            ]),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
            }
        )
        .shadow(color: Color.black.opacity(0.2), radius: 12, x: 0, y: 4)
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let totalSeconds = Int(max(0, time))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }
}
