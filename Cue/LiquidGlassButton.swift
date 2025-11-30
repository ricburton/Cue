//
//  LiquidGlassButton.swift
//  Cue
//
//  Reusable liquid glass button component
//

import SwiftUI

struct LiquidGlassButton: View {
    let action: () -> Void
    let icon: String?
    let text: String?
    let size: CGFloat
    let cornerRadius: CGFloat
    let isPrimary: Bool
    let isCompact: Bool
    let isFullWidth: Bool
    let isSquare: Bool
    let buttonColor: Color?

    init(
        action: @escaping () -> Void,
        icon: String? = nil,
        text: String? = nil,
        size: CGFloat = 64,
        cornerRadius: CGFloat = 18,
        isPrimary: Bool = false,
        isCompact: Bool = false,
        isFullWidth: Bool = false,
        isSquare: Bool = false,
        buttonColor: Color? = nil
    ) {
        self.action = action
        self.icon = icon
        self.text = text
        self.size = size
        self.cornerRadius = cornerRadius
        self.isPrimary = isPrimary
        self.isCompact = isCompact
        self.isFullWidth = isFullWidth
        self.isSquare = isSquare
        self.buttonColor = buttonColor
    }

    var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: isFullWidth ? .infinity : nil)
                .frame(width: frameWidth, height: frameHeight)
                .background(glassBackground)
                .shadow(color: Color.black.opacity(isPrimary ? 0.25 : 0.2), radius: isPrimary ? 12 : 10, x: 0, y: isPrimary ? 4 : 3)
                .shadow(color: Color.black.opacity(isPrimary ? 0.1 : 0.08), radius: isPrimary ? 4 : 3, x: 0, y: isPrimary ? 2 : 1)
        }
    }

    private var frameWidth: CGFloat? {
        if isFullWidth {
            return nil // maxWidth will handle this
        } else if isSquare {
            return size
        } else if isCompact {
            return nil
        } else {
            return size
        }
    }

    private var frameHeight: CGFloat {
        size
    }

    @ViewBuilder
    private var content: some View {
        if let icon = icon, let text = text {
            // Icon + Text layout
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(iconGradient)
                Text(text)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.95))
            }
        } else if let icon = icon {
            // Icon only
            Image(systemName: icon)
                .font(.system(size: isPrimary ? 28 : 22, weight: .semibold))
                .foregroundStyle(iconGradient)
        } else if let text = text {
            // Text only
            Text(text)
                .font(.system(size: isPrimary ? 20 : 16, weight: .semibold))
                .foregroundStyle(iconGradient)
        }
    }

    private var iconGradient: LinearGradient {
        LinearGradient(
            gradient: Gradient(colors: [.white, .white.opacity(0.9)]),
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @ViewBuilder
    private var glassBackground: some View {
        if let color = buttonColor {
            // Solid color background
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(color)
        } else {
            // Glass effect background
            ZStack {
                // Base glass layer with blur
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)

                // Subtle inner glow
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            gradient: Gradient(colors: [
                                Color.white.opacity(isPrimary ? 0.15 : 0.12),
                                Color.white.opacity(isPrimary ? 0.05 : 0.04)
                            ]),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                // Border gradient
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            gradient: Gradient(colors: [
                                Color.white.opacity(isPrimary ? 0.4 : 0.35),
                                Color.white.opacity(isPrimary ? 0.1 : 0.08),
                                Color.white.opacity(isPrimary ? 0.05 : 0.04)
                            ]),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.5
                    )
            }
        }
    }
}
