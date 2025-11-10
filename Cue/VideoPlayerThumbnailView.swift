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
    private let fadeView = UIView()
    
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
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        
        playerLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(playerLayer)
        
        loadingView.backgroundColor = UIColor(white: 0.3, alpha: 0.6)
        loadingView.alpha = 1.0
        addSubview(loadingView)
        
        fadeView.backgroundColor = UIColor.black.withAlphaComponent(0.6)
        fadeView.alpha = 1.0
        addSubview(fadeView)
    }
    
    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
        loadingView.frame = bounds
        fadeView.frame = bounds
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
}

extension VideoPlayerThumbnailView {
final class Coordinator: NSObject {
    private weak var container: PreviewContainerView?
    private var currentAssetIdentifier: String?
    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var snippetWorkItem: DispatchWorkItem?
    private var assetRequestID: PHImageRequestID?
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
        beginLoading(assetIdentifier: assetIdentifier)
    }
    
    private func beginLoading(assetIdentifier: String) {
        currentAssetIdentifier = assetIdentifier
        cancelPendingWork()
        container?.resetOverlays()
        container?.setLoading(visible: true, animated: false)
        container?.setFade(alpha: 1.0, duration: 0)
        isReady = false
        duration = 0
        
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
        guard let asset = fetchResult.firstObject else { return }
        
        let options = PHVideoRequestOptions()
        options.deliveryMode = .fastFormat
        options.isNetworkAccessAllowed = false
        options.version = .original
        
        assetRequestID = PHImageManager.default().requestAVAsset(
            forVideo: asset,
            options: options
        ) { [weak self] avAsset, _, _ in
            guard let self = self, let avAsset = avAsset else { return }
            DispatchQueue.main.async {
                self.preparePlayer(with: avAsset)
            }
        }
    }
    
    private func preparePlayer(with asset: AVAsset) {
        guard let container = container else { return }
        
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = 0
        playerItem.preferredPeakBitRate = 1_000_000
        playerItem.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        playerItem.seekingWaitsForVideoCompositionRendering = false
        
        let player = AVPlayer(playerItem: playerItem)
        player.actionAtItemEnd = .pause
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false
        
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
                    self.playerItemReady()
                }
            }
        }
    }
    
    private func playerItemReady() {
        guard !isReady else { return }
        isReady = true
        container?.setLoading(visible: false, animated: true)
        startInitialSnippet()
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
    
    private func cancelPendingWork() {
        if let requestID = assetRequestID {
            PHImageManager.default().cancelImageRequest(requestID)
            assetRequestID = nil
        }
        
        snippetWorkItem?.cancel()
        snippetWorkItem = nil
        
        statusObservation?.invalidate()
        statusObservation = nil
        
        player?.pause()
        player = nil
        container?.playerLayer.player = nil
    }
    
    deinit {
        cancelPendingWork()
    }
}
}

