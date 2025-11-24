import SwiftUI
import AVFoundation
import Photos

struct VideoPlayerThumbnailView: UIViewRepresentable {
    let assetIdentifier: String
    let size: CGSize
    
    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.frame = CGRect(origin: .zero, size: size)
        context.coordinator.attach(to: view)
        context.coordinator.loadIfNeeded(assetIdentifier: assetIdentifier)
        return view
    }
    
    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        uiView.frame = CGRect(origin: .zero, size: size)
        context.coordinator.attach(to: uiView)
        context.coordinator.loadIfNeeded(assetIdentifier: assetIdentifier)
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }
}

final class PreviewContainerView: UIView {
    let playerLayer = AVPlayerLayer()
    private let loadingView = UIView()
    private let loadingGradientLayer = CAGradientLayer()
    private let fadeView = UIView()
    private var staticImageLayer: CALayer?
    var assetIdentifier: String? {
        didSet {
            updateLoadingGradient()
        }
    }
    
    // Gentle sunrise color palette
    private static let sunriseColors: [UIColor] = [
        UIColor(red: 1.0, green: 0.95, blue: 0.85, alpha: 1.0), // Soft cream
        UIColor(red: 1.0, green: 0.92, blue: 0.80, alpha: 1.0), // Warm peach
        UIColor(red: 1.0, green: 0.88, blue: 0.75, alpha: 1.0), // Light coral
        UIColor(red: 0.98, green: 0.85, blue: 0.70, alpha: 1.0), // Peach
        UIColor(red: 0.95, green: 0.82, blue: 0.65, alpha: 1.0), // Apricot
        UIColor(red: 0.92, green: 0.80, blue: 0.60, alpha: 1.0), // Warm orange
        UIColor(red: 0.90, green: 0.78, blue: 0.55, alpha: 1.0), // Soft amber
        UIColor(red: 0.88, green: 0.75, blue: 0.50, alpha: 1.0), // Golden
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

        // Enhanced rendering settings for better quality
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.needsDisplayOnBoundsChange = true

        // Enable better rendering quality
        if #available(iOS 17.0, *) {
            playerLayer.pixelBufferAttributes = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
        }

        layer.addSublayer(playerLayer)
        
        // Setup loading view with gradient
        loadingView.alpha = 1.0
        loadingGradientLayer.cornerRadius = 10
        loadingGradientLayer.cornerCurve = .continuous
        loadingView.layer.addSublayer(loadingGradientLayer)
        addSubview(loadingView)
        
        fadeView.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        fadeView.alpha = 1.0
        addSubview(fadeView)
        
        updateLoadingGradient()
    }
    
    private func updateLoadingGradient() {
        guard let assetIdentifier = assetIdentifier else {
            // Default gradient if no identifier
            loadingGradientLayer.colors = [
                Self.sunriseColors[0].cgColor,
                Self.sunriseColors[1].cgColor
            ]
            return
        }
        
        // Use assetIdentifier to generate a consistent but unique gradient for each video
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        loadingView.frame = bounds
        loadingGradientLayer.frame = bounds
        fadeView.frame = bounds
        staticImageLayer?.frame = bounds
        CATransaction.commit()
    }

    func resetOverlays() {
        loadingView.alpha = 1.0
        fadeView.alpha = 1.0
    }
    
    func setLoading(visible: Bool, animated: Bool) {
        let changes = {
            self.loadingView.alpha = visible ? 1.0 : 0.0
        }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut], animations: changes, completion: nil)
        } else {
            changes()
        }
    }
    
    func setFade(alpha: CGFloat, duration: TimeInterval, completion: (() -> Void)? = nil) {
        let clampedAlpha = max(0, min(1, alpha))
        let changes = {
            self.fadeView.alpha = clampedAlpha
        }
        guard duration > 0 else {
            changes()
            completion?()
            return
        }
        
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut], animations: changes) { _ in
            completion?()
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
    private weak var container: PreviewContainerView?
    private var currentAssetIdentifier: String?
    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var snippetWorkItem: DispatchWorkItem?
    private var assetRequestID: PHImageRequestID?
    private var loadingTask: Task<Void, Never>?
    private var loadToken: PreviewLoadCoordinator.Token?
    private var fallbackWorkItem: DispatchWorkItem?
    private var duration: Double = 0
    private var isTransitioning = false
    private var isReady = false

    private let snippetLength: Double = 3.0
    private let fadeDuration: TimeInterval = 0.35

    func attach(to container: PreviewContainerView) {
        self.container = container
    }

    func loadIfNeeded(assetIdentifier: String) {
        guard currentAssetIdentifier != assetIdentifier || player == nil else { return }

        cancelPendingWork()

        loadingTask?.cancel()
        loadingTask = Task { [weak self] in
            guard let self = self else { return }
            let token = await PreviewLoadCoordinator.shared.acquireSlot(for: assetIdentifier)
            guard !Task.isCancelled else {
                await PreviewLoadCoordinator.shared.release(token)
                return
            }

            await MainActor.run {
                self.loadToken = token
                self.beginLoading(assetIdentifier: assetIdentifier)
            }
        }
    }

    private func beginLoading(assetIdentifier: String) {
        currentAssetIdentifier = assetIdentifier
        container?.assetIdentifier = assetIdentifier // Set identifier for gradient
        container?.resetOverlays()
        container?.setLoading(visible: true, animated: false)
        container?.setFade(alpha: 1.0, duration: 0)
        isReady = false
        duration = 0

        // FASTEST: Check for cached static thumbnail first (synchronous!)
        if let cachedThumbnail = ScrubberThumbnailCache.shared.loadThumbnail(for: assetIdentifier) {
            // Display static thumbnail immediately - instant load!
            displayStaticThumbnail(cachedThumbnail)
            // Continue loading animated preview in background
            loadAnimatedPreview(assetIdentifier: assetIdentifier)
            return
        }

        // If no static thumbnail, fall back to normal flow
        loadAnimatedPreview(assetIdentifier: assetIdentifier)
    }

    private func displayStaticThumbnail(_ thumbnail: UIImage) {
        guard let container = container else { return }
        container.showStaticThumbnail(thumbnail)
        container.setLoading(visible: false, animated: true)
        container.setFade(alpha: 0.0, duration: fadeDuration)
    }

    private func loadAnimatedPreview(assetIdentifier: String) {
        // First, check for cached preview
        if let previewURL = VideoPreviewCache.shared.getPreviewURL(for: assetIdentifier) {
            // Use cached preview - much faster!
            let asset = AVAsset(url: previewURL)
            preparePlayer(with: asset, isPreview: true)
            return
        }

        scheduleFallbackLoad(for: assetIdentifier)

        // If no cached preview, generate it in background and use full video as fallback
        // Start generating preview in background (non-blocking)
        VideoPreviewCache.shared.generatePreview(for: assetIdentifier) { [weak self] previewURL in
            guard let self = self else { return }
            // If preview was generated, use it
            if let previewURL = previewURL {
                DispatchQueue.main.async {
                    // Only use preview if we're still loading the same asset
                    if self.currentAssetIdentifier == assetIdentifier {
                        self.cancelFallback()
                        let asset = AVAsset(url: previewURL)
                        self.preparePlayer(with: asset, isPreview: true)
                    }
                }
            } else {
                // Fallback to full video if preview generation failed
                self.loadFullVideoIfNeeded(assetIdentifier: assetIdentifier)
            }
        }
    }

    private func loadFullVideoIfNeeded(assetIdentifier: String) {
        guard !isReady else { return }
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else {
            finishLoading()
            return
        }

        let options = PHVideoRequestOptions()
        options.deliveryMode = .highQualityFormat  // Better quality for rendering
        options.isNetworkAccessAllowed = false
        options.version = .original
        
        assetRequestID = PHImageManager.default().requestAVAsset(
            forVideo: asset,
            options: options
        ) { [weak self] avAsset, _, _ in
            guard let self = self else { return }
            guard let avAsset = avAsset else {
                self.finishLoading()
                return
            }
            DispatchQueue.main.async {
                // Only use full video if we don't have a preview ready
                if self.currentAssetIdentifier == assetIdentifier && !self.isReady {
                    self.preparePlayer(with: avAsset, isPreview: false)
                } else {
                    self.finishLoading()
                }
            }
        }
    }
    
    private func preparePlayer(with asset: AVAsset, isPreview: Bool) {
        guard let container = container else { return }

        cancelFallback()

        // Ensure the static thumbnail layer doesn't overlay the player once video is ready
        container.clearStaticThumbnail()

        // Cancel any pending full video load if we have a preview
        if isPreview, let requestID = assetRequestID {
            PHImageManager.default().cancelImageRequest(requestID)
            assetRequestID = nil
        }
        
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = 0
        // Significantly increased bitrate for better quality rendering
        playerItem.preferredPeakBitRate = isPreview ? 2_500_000 : 5_000_000 // 5x higher quality
        playerItem.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        playerItem.seekingWaitsForVideoCompositionRendering = false

        // Enhanced video composition settings for better rendering
        if #available(iOS 16.0, *) {
            playerItem.preferredMaximumResolution = CGSize(width: 1920, height: 1080)
        }

        let player = AVPlayer(playerItem: playerItem)
        player.actionAtItemEnd = .none // We'll handle looping manually for previews
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false

        // Enable better rendering quality
        if #available(iOS 16.0, *) {
            player.appliesMediaSelectionCriteriaAutomatically = true
        }
        
        container.playerLayer.player = player
        self.player = player
        
        duration = asset.duration.seconds
        if !duration.isFinite || duration <= 0 {
            duration = playerItem.duration.seconds
        }
        if !duration.isFinite || duration <= 0 {
            duration = snippetLength
        }
        
        statusObservation = playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard let self = self else { return }
            if item.status == .readyToPlay {
                DispatchQueue.main.async {
                    self.statusObservation?.invalidate()
                    self.statusObservation = nil
                    self.playerItemReady(isPreview: isPreview)
                }
            }
        }
    }
    
    private func playerItemReady(isPreview: Bool) {
        guard !isReady else { return }
        isReady = true
        finishLoading()
        container?.setLoading(visible: false, animated: true)

        if isPreview {
            // For preview videos, just play from start and let it loop
            startPreviewPlayback()
        } else {
            // For full videos, use the snippet-based playback
            startInitialSnippet()
        }
    }
    
    private func startPreviewPlayback() {
        guard let player = player else { return }
        
        // Seek to start and play
        player.seek(to: .zero) { [weak self] finished in
            guard let self = self, finished else { return }
            player.play()
            self.container?.setFade(alpha: 0.0, duration: self.fadeDuration)
        }
        
        // Set up loop notification
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(previewDidLoop),
            name: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem
        )
    }
    
    @objc private func previewDidLoop() {
        guard let player = player else { return }
        player.seek(to: .zero) { finished in
            if finished {
                player.play()
            }
        }
    }
    
    private func startInitialSnippet() {
        guard let player = player else { return }
        let start = randomStartTime()
        isTransitioning = true
        
        player.pause()
        player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            guard let self = self else { return }
            guard finished else {
                self.isTransitioning = false
                return
            }
            
            player.play()
            self.container?.setFade(alpha: 0.0, duration: self.fadeDuration) { [weak self] in
                guard let self = self else { return }
                self.isTransitioning = false
                self.scheduleNextSnippet()
            }
        }
    }
    
    private func scheduleNextSnippet() {
        snippetWorkItem?.cancel()
        guard player != nil else { return }
        
        let delay = max(0.6, snippetLength - fadeDuration)
        let workItem = DispatchWorkItem { [weak self] in
            self?.transitionToNextSnippet()
        }
        snippetWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }
    
    private func transitionToNextSnippet() {
        guard !isTransitioning, let player = player else { return }
        isTransitioning = true
        let nextStart = randomStartTime()
        
        container?.setFade(alpha: 1.0, duration: fadeDuration) { [weak self] in
            guard let self = self else { return }

            player.pause()
            player.seek(to: nextStart, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    if finished {
                        player.play()
                    }
                    
                    self.container?.setFade(alpha: 0.0, duration: self.fadeDuration) { [weak self] in
                        guard let self = self else { return }
                        self.isTransitioning = false
                        self.scheduleNextSnippet()
                    }
                }
            }
        }
    }
    
    private func randomStartTime() -> CMTime {
        guard duration > snippetLength else {
            return .zero
        }
        let maxStart = duration - snippetLength
        let start = Double.random(in: 0...maxStart)
        return CMTime(seconds: start, preferredTimescale: 600)
    }

    private func scheduleFallbackLoad(for assetIdentifier: String) {
        cancelFallback()
        let workItem = DispatchWorkItem { [weak self] in
            self?.loadFullVideoIfNeeded(assetIdentifier: assetIdentifier)
        }
        fallbackWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: workItem)
    }

    private func cancelFallback() {
        fallbackWorkItem?.cancel()
        fallbackWorkItem = nil
    }

    private func finishLoading() {
        cancelFallback()
        if let token = loadToken {
            Task { await PreviewLoadCoordinator.shared.release(token) }
            loadToken = nil
        }
    }

    private func cancelPendingWork() {
        loadingTask?.cancel()
        loadingTask = nil
        cancelFallback()
        finishLoading()
        if let requestID = assetRequestID {
            PHImageManager.default().cancelImageRequest(requestID)
            assetRequestID = nil
        }
        
        snippetWorkItem?.cancel()
        snippetWorkItem = nil
        
        statusObservation?.invalidate()
        statusObservation = nil
        
        // Remove loop notification observer
        NotificationCenter.default.removeObserver(self, name: .AVPlayerItemDidPlayToEndTime, object: nil)
        
        player?.pause()
        player = nil
        container?.playerLayer.player = nil
    }
    
    deinit {
        cancelPendingWork()
    }
}
}

