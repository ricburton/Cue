//
//  SimpleScrubberView.swift
//  Cue
//
//  Simple audio scrubber without bookmark hearts
//  Used when bookmarks are displayed in a separate list
//

import SwiftUI

struct SimpleScrubberView: View {
    @Binding var currentTime: TimeInterval
    let duration: TimeInterval
    @Binding var isDragging: Bool
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        VStack(spacing: 12) {
            // Time labels
            HStack {
                Text(formatTime(currentTime))
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.9))

                Spacer()

                Text(formatTime(duration))
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.9))
            }

            // Scrubber track
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    // Background track
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.white.opacity(0.2))
                        .frame(height: 12)

                    // Progress track
                    RoundedRectangle(cornerRadius: 6)
                        .fill(
                            LinearGradient(
                                gradient: Gradient(colors: [
                                    Color.orange.opacity(0.9),
                                    Color.orange.opacity(0.7)
                                ]),
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: duration > 0 ? geometry.size.width * CGFloat(currentTime / duration) : 0, height: 12)
                        .animation(isDragging ? nil : .easeOut(duration: 0.2), value: currentTime)

                    // Thumb
                    Circle()
                        .fill(
                            LinearGradient(
                                gradient: Gradient(colors: [
                                    Color.white,
                                    Color.white.opacity(0.9)
                                ]),
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 32, height: 32)
                        .shadow(color: .black.opacity(0.3), radius: 6, x: 0, y: 2)
                        .offset(x: duration > 0 ? geometry.size.width * CGFloat(currentTime / duration) - 16 : -16)
                        .animation(isDragging ? nil : .easeOut(duration: 0.2), value: currentTime)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    isDragging = true
                                    let newValue = max(0, min(1, Double(value.location.x / geometry.size.width)))
                                    currentTime = newValue * duration
                                }
                                .onEnded { value in
                                    let newValue = max(0, min(1, Double(value.location.x / geometry.size.width)))
                                    currentTime = newValue * duration
                                    onSeek(currentTime)
                                    isDragging = false  // Reset so time observer can update again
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
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.ultraThinMaterial)
                .opacity(0.6)
        )
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let totalSeconds = Int(time)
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
