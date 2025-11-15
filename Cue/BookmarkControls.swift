//
//  BookmarkControls.swift
//  Cue
//
//  Bookmark navigation controls component
//

import SwiftUI

struct BookmarkControls: View {
    let videoIdentifier: String
    let currentTime: Double
    let isBookmarked: Bool
    let hasNextBookmark: Bool
    let hasPreviousBookmark: Bool
    let onToggleBookmark: () -> Void
    let onPreviousBookmark: () -> Void
    let onNextBookmark: () -> Void

    var body: some View {
        HStack(spacing: 20) {
            // Previous bookmark button
            Button(action: onPreviousBookmark) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white.opacity(hasPreviousBookmark ? 1.0 : 0.4))
                    .frame(width: 48, height: 48)
                    .background(
                        Circle()
                            .fill(.ultraThinMaterial)
                            .opacity(hasPreviousBookmark ? 1.0 : 0.6)
                    )
            }
            .disabled(!hasPreviousBookmark)

            // Heart bookmark button (larger, more prominent)
            Button(action: onToggleBookmark) {
                Image(systemName: isBookmarked ? "heart.fill" : "heart")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(
                        isBookmarked
                            ? LinearGradient(
                                gradient: Gradient(colors: [
                                    Color.red.opacity(0.9),
                                    Color.pink.opacity(0.8)
                                ]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            : LinearGradient(
                                gradient: Gradient(colors: [.white, .white.opacity(0.9)]),
                                startPoint: .top,
                                endPoint: .bottom
                            )
                    )
                    .frame(width: 56, height: 56)
                    .background(
                        ZStack {
                            Circle()
                                .fill(.ultraThinMaterial)

                            // Subtle inner glow
                            Circle()
                                .fill(
                                    LinearGradient(
                                        gradient: Gradient(colors: [
                                            Color.white.opacity(isBookmarked ? 0.2 : 0.12),
                                            Color.white.opacity(isBookmarked ? 0.1 : 0.04)
                                        ]),
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                            // Border
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        gradient: Gradient(colors: [
                                            Color.white.opacity(isBookmarked ? 0.5 : 0.35),
                                            Color.white.opacity(isBookmarked ? 0.2 : 0.08)
                                        ]),
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 1.5
                                )
                        }
                    )
                    .shadow(color: isBookmarked ? Color.red.opacity(0.3) : Color.black.opacity(0.2), radius: 8, x: 0, y: 2)
            }
            .scaleEffect(isBookmarked ? 1.05 : 1.0)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: isBookmarked)

            // Next bookmark button
            Button(action: onNextBookmark) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.white.opacity(hasNextBookmark ? 1.0 : 0.4))
                    .frame(width: 48, height: 48)
                    .background(
                        Circle()
                            .fill(.ultraThinMaterial)
                            .opacity(hasNextBookmark ? 1.0 : 0.6)
                    )
            }
            .disabled(!hasNextBookmark)
        }
        .padding(.vertical, 12)
    }
}
