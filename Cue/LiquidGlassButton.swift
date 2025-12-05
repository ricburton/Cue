//
//  LiquidGlassButton.swift
//  Cue
//
//  Refined liquid glass button with modern iOS aesthetics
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

    @State private var isPressed = false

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
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .shadow(color: Color.black.opacity(isPrimary ? 0.35 : 0.25), radius: isPrimary ? 16 : 12, x: 0, y: isPrimary ? 6 : 4)
                .shadow(color: Color.white.opacity(0.05), radius: 1, x: 0, y: -1)
                .scaleEffect(isPressed ? 0.96 : 1.0)
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isPressed)
        }
        .buttonStyle(PlainButtonStyle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in isPressed = true }
                .onEnded { _ in isPressed = false }
        )
    }

    private var frameWidth: CGFloat? {
        if isFullWidth {
            return nil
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
            VStack(spacing: 1) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(iconGradient)
                Text(text)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.9))
            }
        } else if let icon = icon {
            Image(systemName: icon)
                .font(.system(size: isPrimary ? 26 : 20, weight: .medium))
                .foregroundStyle(iconGradient)
        } else if let text = text {
            Text(text)
                .font(.system(size: isPrimary ? 18 : 14, weight: .semibold, design: .rounded))
                .foregroundStyle(iconGradient)
        }
    }

    private var iconGradient: LinearGradient {
        LinearGradient(
            gradient: Gradient(colors: [.white, .white.opacity(0.85)]),
            startPoint: .top,
            endPoint: .bottom
        )
    }

    @ViewBuilder
    private var glassBackground: some View {
        if let color = buttonColor {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(color)

                // Subtle highlight on colored buttons
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            gradient: Gradient(colors: [
                                Color.white.opacity(0.2),
                                Color.clear
                            ]),
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
            }
        } else {
            ZStack {
                // Deep glass layer
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)

                // Inner highlight gradient for depth
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            gradient: Gradient(stops: [
                                .init(color: Color.white.opacity(isPrimary ? 0.18 : 0.14), location: 0),
                                .init(color: Color.white.opacity(isPrimary ? 0.08 : 0.06), location: 0.5),
                                .init(color: Color.white.opacity(isPrimary ? 0.02 : 0.01), location: 1)
                            ]),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                // Refined border with multi-stop gradient
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            gradient: Gradient(stops: [
                                .init(color: Color.white.opacity(isPrimary ? 0.5 : 0.4), location: 0),
                                .init(color: Color.white.opacity(isPrimary ? 0.15 : 0.1), location: 0.5),
                                .init(color: Color.white.opacity(isPrimary ? 0.05 : 0.03), location: 1)
                            ]),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: isPrimary ? 1.0 : 0.75
                    )
            }
        }
    }
}
