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

    func showThumbnail(_ image: UIImage, animated: Bool = true) {
        imageView.image = image

        // Only animate the very first reveal; a cached thumbnail or an image
        // swap on cell reuse must appear instantly or scrolling flickers
        guard animated && imageView.alpha < 1.0 else {
            imageView.layer.removeAllAnimations()
            loadingView.layer.removeAllAnimations()
            imageView.alpha = 1.0
            loadingView.alpha = 0.0
            return
        }

        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut]) {
            self.imageView.alpha = 1.0
            self.loadingView.alpha = 0.0
        }
    }

    func showLoading() {
        // Switch to the loading state instantly - animating here fights with
        // fast-arriving thumbnails and produces a visible flash
        imageView.layer.removeAllAnimations()
        loadingView.layer.removeAllAnimations()
        loadingView.alpha = 1.0
        imageView.alpha = 0.0
        imageView.image = nil
    }

}

extension VideoPlayerThumbnailView {
    final class Coordinator: NSObject {
        private var currentAssetIdentifier: String?
        private var loadTask: Task<Void, Never>?

        func loadThumbnail(for assetIdentifier: String, in container: ThumbnailContainerView) {
            // Prevent re-loading the same thumbnail
            guard currentAssetIdentifier != assetIdentifier else { return }
            currentAssetIdentifier = assetIdentifier

            // Cancel any pending load task
            loadTask?.cancel()

            // Check for cached thumbnail first (synchronous, non-blocking)
            // No fade for cached images - they should be there "immediately"
            if let cachedThumbnail = ScrubberThumbnailCache.shared.loadThumbnailSync(for: assetIdentifier) {
                container.showThumbnail(cachedThumbnail, animated: false)
                return
            }

            // Show loading state
            container.showLoading()

            // Generate thumbnail using async API
            loadTask = Task {
                let thumbnail = await ScrubberThumbnailCache.shared.loadThumbnail(for: assetIdentifier)

                // Check if cancelled or asset changed
                guard !Task.isCancelled, self.currentAssetIdentifier == assetIdentifier else {
                    return
                }

                if let thumbnail = thumbnail {
                    await MainActor.run {
                        container.showThumbnail(thumbnail)
                    }
                }
            }
        }
    }
}
