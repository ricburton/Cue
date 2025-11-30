//
//  TrackNavigationControls.swift
//  Cue
//
//  Red navigation buttons for track navigation (previous, favorite, next)
//

import SwiftUI

struct TrackNavigationControls: View {
    let isFavorited: Bool
    let hasPrevious: Bool
    let hasNext: Bool
    let onPrevious: () -> Void
    let onFavorite: () -> Void
    let onNext: () -> Void

    // Red color matching the design
    private let redColor = Color(red: 0.95, green: 0.30, blue: 0.30)

    var body: some View {
        HStack(spacing: 8) {
            // Previous track button
            LiquidGlassButton(
                action: onPrevious,
                icon: "chevron.backward",
                size: 52,
                cornerRadius: 14,
                buttonColor: hasPrevious ? redColor : redColor.opacity(0.4)
            )
            .frame(width: 80)
            .disabled(!hasPrevious)

            // Favorite button (larger, center)
            LiquidGlassButton(
                action: onFavorite,
                icon: isFavorited ? "heart.fill" : "heart",
                size: 52,
                cornerRadius: 14,
                buttonColor: redColor
            )
            .frame(maxWidth: .infinity)

            // Next track button
            LiquidGlassButton(
                action: onNext,
                icon: "chevron.forward",
                size: 52,
                cornerRadius: 14,
                buttonColor: hasNext ? redColor : redColor.opacity(0.4)
            )
            .frame(width: 80)
            .disabled(!hasNext)
        }
        .padding(.horizontal, 12)
    }
}
