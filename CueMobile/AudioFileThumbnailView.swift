import SwiftUI

struct AudioCover: View {
    let file: AudioFile?

    var body: some View {
        GeometryReader { proxy in
            if let image = file?.artwork {
                Image(uiImage: image)
                    .resizable().scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            } else {
                Canvas { context, size in
                    let rect = CGRect(origin: .zero, size: size)
                    let palettes: [[Color]] = [
                        [Color(red: 0.73, green: 0.42, blue: 0.18), Color(red: 0.24, green: 0.13, blue: 0.10)],
                        [Color(red: 0.39, green: 0.53, blue: 0.46), Color(red: 0.09, green: 0.20, blue: 0.20)],
                        [Color(red: 0.60, green: 0.39, blue: 0.49), Color(red: 0.25, green: 0.14, blue: 0.19)]
                    ]
                    let seed = (file?.title ?? "").utf8.reduce(0) { ($0 + Int($1)) % palettes.count }
                    context.fill(Path(rect), with: .linearGradient(Gradient(colors: palettes[seed]), startPoint: .zero,
                                                                   endPoint: CGPoint(x: size.width, y: size.height)))
                    let diameter = min(size.width, size.height) * 0.84
                    let center = CGPoint(x: size.width * 0.55, y: size.height * 0.51)
                    func disc(_ fraction: CGFloat) -> Path {
                        let radius = diameter * fraction / 2
                        return Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                      width: 2 * radius, height: 2 * radius))
                    }
                    context.fill(disc(1), with: .linearGradient(Gradient(colors: [.black.opacity(0.90), .white.opacity(0.12), .black.opacity(0.86)]),
                                                                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
                    for ring in stride(from: 0.38, through: 0.99, by: 0.027) {
                        context.stroke(disc(ring), with: .color(.white.opacity(0.2)), lineWidth: diameter * 0.002)
                    }
                    context.fill(disc(0.33), with: .color(Color(red: 0.90, green: 0.77, blue: 0.52)))
                    context.fill(disc(0.045), with: .color(.black.opacity(0.8)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
