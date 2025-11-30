import SwiftUI
import AVFoundation
import Photos

/// Simple video thumbnail view for grid display
struct VideoPlayerThumbnailView: UIViewRepresentable {
    let assetIdentifier: String
    let size: CGSize

    func makeUIView(context: Context) -> ThumbnailContainerView {
        let view = ThumbnailContainerView()
        view.frame = CGRect(origin: .zero, size: size)
        view.assetIdentifier = assetIdentifier
        context.coordinator.loadThumbnail(for: assetIdentifier, in: view)
        return view
    }

    func updateUIView(_ uiView: ThumbnailContainerView, context: Context) {
        uiView.frame = CGRect(origin: .zero, size: size)
        if uiView.assetIdentifier != assetIdentifier {
            uiView.assetIdentifier = assetIdentifier
            context.coordinator.loadThumbnail(for: assetIdentifier, in: uiView)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
}

final class ThumbnailContainerView: UIView {
    let imageView = UIImageView()
    let loadingView = UIView()
    let loadingGradientLayer = CAGradientLayer()

    var assetIdentifier: String? {
        didSet {
            updateLoadingGradient()
        }
    }

    // Gentle sunrise color palette for loading state
    private static let sunriseColors: [UIColor] = [
        UIColor(red: 1.0, green: 0.95, blue: 0.85, alpha: 1.0),
        UIColor(red: 1.0, green: 0.92, blue: 0.80, alpha: 1.0),
        UIColor(red: 1.0, green: 0.88, blue: 0.75, alpha: 1.0),
        UIColor(red: 0.98, green: 0.85, blue: 0.70, alpha: 1.0),
        UIColor(red: 0.95, green: 0.82, blue: 0.65, alpha: 1.0),
        UIColor(red: 0.92, green: 0.80, blue: 0.60, alpha: 1.0),
        UIColor(red: 0.90, green: 0.78, blue: 0.55, alpha: 1.0),
        UIColor(red: 0.88, green: 0.75, blue: 0.50, alpha: 1.0),
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        clipsToBounds = true
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous

        // Image view for displaying thumbnail
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.alpha = 0
        addSubview(imageView)

        // Loading gradient view
        loadingGradientLayer.cornerRadius = 10
        loadingGradientLayer.cornerCurve = .continuous
        loadingView.layer.addSublayer(loadingGradientLayer)
        addSubview(loadingView)

        updateLoadingGradient()
    }

    private func updateLoadingGradient() {
        guard let assetIdentifier = assetIdentifier else {
            loadingGradientLayer.colors = [
                Self.sunriseColors[0].cgColor,
                Self.sunriseColors[1].cgColor
            ]
            return
        }

        // Use assetIdentifier to generate a consistent but unique gradient
        let hash = abs(assetIdentifier.hashValue)
        let colorIndex1 = hash % Self.sunriseColors.count
        let colorIndex2 = (hash + 1) % Self.sunriseColors.count
        let colorIndex3 = (hash + 2) % Self.sunriseColors.count

        loadingGradientLayer.colors = [
            Self.sunriseColors[colorIndex1].cgColor,
            Self.sunriseColors[colorIndex2].cgColor,
            Self.sunriseColors[colorIndex3].cgColor
        ]

        loadingGradientLayer.startPoint = CGPoint(x: 0, y: 0)
        loadingGradientLayer.endPoint = CGPoint(x: 1, y: 1)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        loadingView.frame = bounds
        loadingGradientLayer.frame = bounds
    }

    func showThumbnail(_ image: UIImage) {
        imageView.image = image
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut]) {
            self.imageView.alpha = 1.0
            self.loadingView.alpha = 0.0
        }
    }

    func showLoading() {
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut]) {
            self.loadingView.alpha = 1.0
            self.imageView.alpha = 0.0
        }
    }

    func showStaticThumbnail(_ thumbnail: UIImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if staticImageLayer == nil {
            let imageLayer = CALayer()
            imageLayer.contentsGravity = .resizeAspectFill
            imageLayer.masksToBounds = true
            staticImageLayer = imageLayer
            playerLayer.addSublayer(imageLayer)
        }

        staticImageLayer?.frame = bounds
        staticImageLayer?.contents = thumbnail.cgImage

        CATransaction.commit()
    }

    func clearStaticThumbnail() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        staticImageLayer?.removeFromSuperlayer()
        staticImageLayer = nil
        CATransaction.commit()
    }
}

extension VideoPlayerThumbnailView {
    final class Coordinator: NSObject {
        private var currentAssetIdentifier: String?

        func loadThumbnail(for assetIdentifier: String, in container: ThumbnailContainerView) {
            // Prevent re-loading the same thumbnail
            guard currentAssetIdentifier != assetIdentifier else { return }
            currentAssetIdentifier = assetIdentifier

            // Check for cached thumbnail first (synchronous)
            if let cachedThumbnail = ScrubberThumbnailCache.shared.loadThumbnail(for: assetIdentifier) {
                print("✅ VideoThumbnail: Using cached thumbnail")
                container.showThumbnail(cachedThumbnail)
                return
            }

            // Show loading state
            container.showLoading()

            // Generate thumbnail in background
            DispatchQueue.global(qos: .userInitiated).async {
                print("📸 VideoThumbnail: Generating thumbnail...")

                if let thumbnail = ScrubberThumbnailCache.shared.generateThumbnail(for: assetIdentifier) {
                    DispatchQueue.main.async {
                        // Double-check we're still loading the same asset
                        if self.currentAssetIdentifier == assetIdentifier {
                            print("✅ VideoThumbnail: Showing generated thumbnail")
                            container.showThumbnail(thumbnail)
                        }
                    }
                } else {
                    print("⚠️ VideoThumbnail: Failed to generate thumbnail, keeping gradient")
                }
            }
        }
    }
}
