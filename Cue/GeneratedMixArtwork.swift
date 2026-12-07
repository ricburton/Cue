//
//  GeneratedMixArtwork.swift
//  Cue
//
//  A cover for mixes that have no artwork: a gradient seeded by the mix (so each looks
//  different but always the same), a soft waveform, and the artist (or title) set in type.
//  Used in the Library, the shelf, the mini player and on the lock screen.
//

import MediaPlayer
import SwiftUI
import UIKit

nonisolated enum GeneratedMixArtwork {
    /// Deterministic palette per mix (FNV-1a over the seed; stable across launches).
    static func colors(seed: String) -> (UIColor, UIColor) {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in seed.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        let hue = Double(hash % 360) / 360
        let shift = 0.08 + Double((hash >> 16) % 20) / 100
        let first = UIColor(hue: hue, saturation: 0.62, brightness: 0.55, alpha: 1)
        let second = UIColor(hue: (hue + shift).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.22, alpha: 1)
        return (first, second)
    }

    /// The words on the cover: the artist if known, otherwise the title before " - ".
    static func label(title: String, artist: String?) -> String {
        if let artist, !artist.trimmingCharacters(in: .whitespaces).isEmpty { return artist }
        return title.components(separatedBy: " - ").first ?? title
    }

    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 4
        return cache
    }()

    /// Real artwork if the file has it, otherwise a (cached) generated cover.
    static func lockScreenImage(for file: AudioFile) -> UIImage {
        if let artwork = file.artwork { return artwork }
        // A catalog mix's downloaded artwork (as the Library shows it) beats a generated cover.
        if let item = file.catalogItem,
           let real = CatalogArtworkImages.cache.object(forKey: (item.sha256 + "|" + (item.artworkURL?.absoluteString ?? "")) as NSString) {
            return real
        }
        let seed = file.catalogItem?.sha256 ?? file.id
        if let cached = cache.object(forKey: seed as NSString) { return cached }
        let image = image(seed: seed, title: file.title, artist: file.artist)
        cache.setObject(image, forKey: seed as NSString)
        return image
    }

    /// Lock-screen artwork. Built here (nonisolated) because MediaPlayer may call the
    /// closure off the main thread.
    static func mediaArtwork(for file: AudioFile) -> MPMediaItemArtwork {
        let image = lockScreenImage(for: file)
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// A bitmap for the lock screen / Control Center.
    static func image(seed: String, title: String, artist: String?, side: CGFloat = 600) -> UIImage {
        let (first, second) = colors(seed: seed)
        let size = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1 // 600 px is plenty for the lock screen; screen scale made it 1800 px.
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: [first.cgColor, second.cgColor] as CFArray, locations: [0, 1])!
            cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
            // Waveform bars along the bottom third, deterministic per mix.
            let bars = 28
            let barWidth = side / CGFloat(bars * 2)
            var value = seed.utf8.reduce(UInt32(7)) { $0 &* 31 &+ UInt32($1) }
            UIColor.white.withAlphaComponent(0.22).setFill()
            for index in 0..<bars {
                value = value &* 1_103_515_245 &+ 12_345
                let height = side * (0.06 + CGFloat(value % 100) / 100 * 0.22)
                let x = CGFloat(index) * barWidth * 2 + barWidth / 2
                UIBezierPath(roundedRect: CGRect(x: x, y: side * 0.92 - height, width: barWidth, height: height),
                             cornerRadius: barWidth / 2).fill()
            }
            let text = label(title: title, artist: artist)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: side * 0.11, weight: .heavy),
                .foregroundColor: UIColor.white.withAlphaComponent(0.92),
                .paragraphStyle: paragraph,
            ]
            (text as NSString).draw(with: CGRect(x: side * 0.08, y: side * 0.08, width: side * 0.84, height: side * 0.5),
                                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                    attributes: attributes, context: nil)
        }
    }
}

/// SwiftUI version for lists (cheap: gradient + text, no bitmap).
struct GeneratedMixArtworkView: View {
    let seed: String
    let title: String
    let artist: String?

    var body: some View {
        let (first, second) = GeneratedMixArtwork.colors(seed: seed)
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [Color(uiColor: first), Color(uiColor: second)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "waveform")
                    .font(.system(size: proxy.size.width * 0.5, weight: .light))
                    .foregroundStyle(.white.opacity(0.14))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .offset(x: proxy.size.width * 0.08, y: proxy.size.height * 0.1)
                if proxy.size.width >= 60 {
                    Text(GeneratedMixArtwork.label(title: title, artist: artist))
                        .font(.system(size: max(proxy.size.width * 0.12, 9), weight: .heavy))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(3)
                        .minimumScaleFactor(0.6)
                        .padding(proxy.size.width * 0.08)
                }
            }
        }
    }
}
