import SwiftUI
import MetalKit
import Combine

/// A real curved mesh driven by UIKit's ordinary scrolling and momentum.
struct VideoExperimentRollingTilesView: UIViewControllerRepresentable {
    let context: VideoExperimentDesignContext
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    func makeUIViewController(context: Context) -> VideoExperimentRollController {
        VideoExperimentRollController(design: self.context, reducedMotion: reducedMotion)
    }
    func updateUIViewController(_ controller: VideoExperimentRollController, context: Context) {
        controller.update(design: self.context, reducedMotion: reducedMotion)
    }
    static func dismantleUIViewController(_ controller: VideoExperimentRollController, coordinator: ()) {
        controller.stop()
    }
}

private final class RollAccessibilityElement: UIAccessibilityElement {
    var activate: (() -> Void)?
    override func accessibilityActivate() -> Bool { activate?(); return activate != nil }
}
private final class RollViewport: UIView {
    var scrollAction: ((UIAccessibilityScrollDirection) -> Bool)?
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        scrollAction?(direction) ?? false
    }
}

final class VideoExperimentRollController: UIViewController, UIScrollViewDelegate, UIContextMenuInteractionDelegate {
    private var design: VideoExperimentDesignContext
    private var reducedMotion: Bool
    private let viewport = RollViewport()
    private let scroll = UIScrollView()
    private var metal: MTKView?
    private var renderer: VideoExperimentRollRenderer?
    private var grid = VideoExperimentRollGrid(width: 1, height: 1, count: 0)
    private var followsPlayback = true
    private var prepared = false
    private var frameTasks: [Int: Task<Void, Never>] = [:]
    private var loaded = Set<Int>()
    private var failed = Set<Int>()
    private var savedFramesSubscription: AnyCancellable?
    private var catalogIsLocallyAvailable = false
    private var elements: [Int: RollAccessibilityElement] = [:]
    private var pendingAnnouncement = false
    private var imageGeneration = UUID()
    private var recoveryGeneration = UUID()

    init(design: VideoExperimentDesignContext, reducedMotion: Bool) {
        self.design = design
        self.reducedMotion = reducedMotion
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        view = viewport
        viewport.backgroundColor = .systemBackground
        viewport.accessibilityIdentifier = "experiment.tiles2"
        viewport.isAccessibilityElement = false
        viewport.scrollAction = { [weak self] direction in self?.scrollAccessibly(direction) ?? false }
        scroll.backgroundColor = .clear
        scroll.delegate = self
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.decelerationRate = .normal
        scroll.isAccessibilityElement = false
        scroll.accessibilityElements = []
        scroll.isUserInteractionEnabled = design.isReady
        viewport.addSubview(scroll)

        let mtk = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        mtk.backgroundColor = .clear
        mtk.isOpaque = false
        viewport.addSubview(mtk)
        metal = mtk
        do {
            renderer = try VideoExperimentRollRenderer(view: mtk)
            renderer?.context = design
            renderer?.reducedMotion = reducedMotion
            renderer?.setPlaceholder(design.video.thumbnail)
            renderer?.onRendered = { [weak self] in self?.updateAccessibility() }
        } catch {
            let label = UILabel()
            label.text = "Tiles 2 could not load. Choose another design."
            label.numberOfLines = 0
            label.textAlignment = .center
            label.frame = viewport.bounds
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            viewport.addSubview(label)
            print("Tiles 2 renderer failed: \(error)")
        }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.require(toFail: scroll.panGestureRecognizer)
        scroll.addGestureRecognizer(tap)
        scroll.addInteraction(UIContextMenuInteraction(delegate: self))
        observeSavedFrames()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = viewport.bounds
        metal?.frame = viewport.bounds
        configureBackground()
        let next = VideoExperimentRollGrid(width: viewport.bounds.width, height: viewport.bounds.height, count: design.timeline.sections.count)
        guard next.width > 1, next.height > 1 else { return }
        if next != grid {
            renderer?.invalidateInteraction()
            let oldRow = Int(max(0, (scroll.contentOffset.y + grid.height / 2 - grid.padding) / grid.pitch))
            let anchor = followsPlayback ? (design.activeIndex ?? 0) : min(max(0, grid.count - 1), oldRow * grid.columns)
            grid = next
            scroll.contentSize = CGSize(width: grid.width, height: grid.contentHeight)
            renderer?.grid = grid
            if grid.count > 0 { scroll.setContentOffset(CGPoint(x: 0, y: grid.centeredOffset(for: min(anchor, grid.count - 1))), animated: false) }
            prepared = true
        }
        refresh()
    }

    func update(design: VideoExperimentDesignContext, reducedMotion: Bool) {
        let changedVideo = self.design.video.id != design.video.id
        let changedContent = self.design.video.imageSource.contentIdentifier != design.video.imageSource.contentIdentifier
        let changedCount = self.design.timeline.sections.count != design.timeline.sections.count
        let becameReady = !self.design.isReady && design.isReady
        let previousIndex = self.design.activeIndex
        self.design = design
        self.reducedMotion = reducedMotion
        guard isViewLoaded else { return }
        renderer?.context = design
        renderer?.reducedMotion = reducedMotion
        scroll.isUserInteractionEnabled = design.isReady
        if grid.count != design.timeline.sections.count { view.setNeedsLayout() }
        if changedVideo || changedContent || changedCount {
            imageGeneration = UUID()
            frameTasks.values.forEach { $0.cancel() }
            frameTasks.removeAll()
            loaded.removeAll()
            failed.removeAll()
            elements.removeAll()
            prepared = prepared && !changedVideo && !changedCount
            renderer?.invalidateInteraction()
            viewport.accessibilityElements = []
            if changedVideo { followsPlayback = true }
            if changedVideo || changedContent {
                renderer?.setPlaceholder(design.video.thumbnail)
                observeSavedFrames()
            }
            if changedVideo {
                grid = VideoExperimentRollGrid(width: 1, height: 1, count: 0)
            }
            view.setNeedsLayout()
        } else if becameReady {
            retryFailedFrames()
        }
        if prepared, followsPlayback, previousIndex != design.activeIndex, let index = design.activeIndex, index < grid.count {
            scroll.setContentOffset(CGPoint(x: 0, y: grid.centeredOffset(for: index)), animated: !reducedMotion)
        }
        refresh()
    }

    func stop() {
        savedFramesSubscription?.cancel()
        savedFramesSubscription = nil
        imageGeneration = UUID()
        frameTasks.values.forEach { $0.cancel() }
        frameTasks.removeAll()
        renderer?.onRendered = nil
        renderer?.context = nil
        scroll.delegate = nil
        metal?.delegate = nil
    }

    private func observeSavedFrames() {
        savedFramesSubscription?.cancel()
        savedFramesSubscription = nil
        catalogIsLocallyAvailable = false
        let source = design.video.imageSource
        guard let item = source.catalogItem else { return }
        savedFramesSubscription = CatalogMediaTransfer.shared.$savedItems.sink { [weak self] saved in
            guard let self, self.design.video.imageSource.contentIdentifier == source.contentIdentifier else { return }
            // Saved records are keyed by SHA, and their publisher metadata can
            // belong to another catalog ID sharing the same bytes.
            let available = saved.contains { $0.sha256 == item.sha256 && $0.byteSize == item.byteSize }
                && CatalogMediaTransfer.shared.localURL(for: item) != nil
            let becameAvailable = !self.catalogIsLocallyAvailable && available
            self.catalogIsLocallyAvailable = available
            if becameAvailable { self.retryFailedFrames() }
        }
    }

    private func retryFailedFrames() {
        // A pending shared decode may still succeed. If it fails, its captured
        // recovery generation grants one fresh attempt after the cache removes
        // the completed request, without rejoining the same failing decoder.
        recoveryGeneration = UUID()
        failed.removeAll()
        refresh()
    }

    private func configureBackground() {
        let color = UIColor.systemBackground.resolvedColor(with: traitCollection)
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        metal?.clearColor = MTLClearColor(red: r, green: g, blue: b, alpha: 1)
    }

    private func refresh() {
        guard prepared, grid.count == design.timeline.sections.count else { return }
        renderer?.offset = scroll.contentOffset.y
        renderer?.invalidate()
        let geometry = VideoExperimentRollGeometry(width: grid.width, height: grid.height, reducedMotion: reducedMotion)
        let wanted = Set(grid.indices(offset: scroll.contentOffset.y, span: geometry.visibleSourceHalfSpan, extraRows: 1))
        for index in Array(frameTasks.keys) where !wanted.contains(index) {
            frameTasks.removeValue(forKey: index)?.cancel()
        }
        loaded.formIntersection(wanted)
        failed.formIntersection(wanted)
        renderer?.retainImages(wanted)
        for index in wanted where !loaded.contains(index) && !failed.contains(index) && frameTasks[index] == nil {
            let section = design.timeline.sections[index]
            let source = design.video.imageSource
            let generation = imageGeneration
            let recovery = recoveryGeneration
            frameTasks[index] = Task { [weak self] in
                let image = await VideoExperimentFrameCache.shared.thumbnail(for: source, at: min(section.start + 1, (section.start + section.end) / 2))
                guard !Task.isCancelled, let self, self.imageGeneration == generation else { return }
                self.frameTasks.removeValue(forKey: index)
                if let image {
                    self.loaded.insert(index)
                    self.renderer?.setImage(image, index: index)
                } else if self.recoveryGeneration == recovery {
                    self.failed.insert(index)
                } else {
                    self.refresh()
                }
            }
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        followsPlayback = false
        pendingAnnouncement = false
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { refresh() }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { updateAccessibility() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { updateAccessibility() }
    }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        updateAccessibility()
        if pendingAnnouncement {
            pendingAnnouncement = false
            UIAccessibility.post(notification: .pageScrolled, argument: visibleDescription)
        }
    }
    private var visibleDescription: String {
        let indices = renderer?.displayedBounds.keys.sorted() ?? []
        guard let first = indices.first, let last = indices.last else { return "Video sections" }
        return "Sections from \(experimentTimestamp(design.timeline.sections[first].start)) to \(experimentTimestamp(design.timeline.sections[last].end))"
    }
    private func scrollAccessibly(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard design.isReady else { return false }
        let sign: Double
        switch direction {
        case .down, .next: sign = 1
        case .up, .previous: sign = -1
        default: return false
        }
        let target = min(max(0, scroll.contentOffset.y + sign * grid.height * 0.65), max(0, grid.contentHeight - grid.height))
        guard abs(target - scroll.contentOffset.y) > 0.5 else { return false }
        followsPlayback = false
        pendingAnnouncement = !reducedMotion
        scroll.setContentOffset(CGPoint(x: 0, y: target), animated: !reducedMotion)
        if reducedMotion { UIAccessibility.post(notification: .pageScrolled, argument: visibleDescription) }
        return true
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, design.isReady,
              let hit = renderer?.hitTest(recognizer.location(in: viewport)),
              design.timeline.sections.indices.contains(hit.index) else { return }
        followsPlayback = false
        let favorites = design.bookmarks(in: design.timeline.sections[hit.index])
        let p = CGPoint(x: hit.uv.x * grid.tileWidth, y: hit.uv.y * grid.tileHeight)
        let inHeart = hypot(p.x - (grid.tileWidth - 15), p.y - 15) <= 12
        if inHeart && favorites.count == 1 { design.onSeek(favorites[0].timestamp) }
        else if inHeart && !favorites.isEmpty { presentFavorites(favorites, anchor: recognizer.location(in: viewport)) }
        else { design.onSeek(design.timeline.sections[hit.index].start) }
    }

    private func seek(_ timestamp: TimeInterval) {
        guard design.isReady else { return }
        followsPlayback = false
        design.onSeek(timestamp)
    }
    private func presentFavorites(_ favorites: [VideoBookmark], anchor: CGPoint) {
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        for favorite in favorites {
            sheet.addAction(UIAlertAction(title: "Play favourite at \(experimentTimestamp(favorite.timestamp))", style: .default) { [weak self] _ in self?.seek(favorite.timestamp) })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = viewport
        sheet.popoverPresentationController?.sourceRect = CGRect(origin: anchor, size: CGSize(width: 1, height: 1))
        present(sheet, animated: true)
    }

    private func updateAccessibility() {
        guard let renderer else { return }
        let bounds = renderer.displayedBounds.filter {
            design.timeline.sections.indices.contains($0.key) && $0.value.height >= 5 && viewport.bounds.intersects($0.value)
        }
        for index in bounds.keys {
            let element = elements[index] ?? RollAccessibilityElement(accessibilityContainer: viewport)
            let section = design.timeline.sections[index]
            let favorites = design.bookmarks(in: section)
            element.accessibilityIdentifier = "experiment.tiles2.section.\(index)"
            element.accessibilityLabel = "Video section starting at \(Int(section.start / 60)) minutes"
            element.accessibilityValue = design.activeIndex == index ? "Current section" : favorites.isEmpty ? nil : "Contains favourites"
            element.accessibilityTraits = design.isReady ? [.button] : [.button, .notEnabled]
            if design.activeIndex == index { element.accessibilityTraits.insert(.selected) }
            element.accessibilityFrameInContainerSpace = bounds[index]!
            element.activate = { [weak self] in self?.seek(section.start) }
            element.accessibilityCustomActions = favorites.flatMap { favorite in
                [UIAccessibilityCustomAction(name: "Jump to favourite at \(experimentTimestamp(favorite.timestamp))") { [weak self] _ in self?.seek(favorite.timestamp); return true },
                 UIAccessibilityCustomAction(name: "Remove favourite at \(experimentTimestamp(favorite.timestamp))") { [weak self] _ in self?.design.onDeleteBookmark(favorite); return true }]
            }
            elements[index] = element
        }
        elements = elements.filter { bounds[$0.key] != nil }
        viewport.accessibilityElements = bounds.keys.sorted().compactMap { elements[$0] }
        // Native accessibility paging is also available to switch-control users.
        viewport.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Scroll forward") { [weak self] _ in self?.scrollAccessibly(.down) ?? false },
            UIAccessibilityCustomAction(name: "Scroll backward") { [weak self] _ in self?.scrollAccessibly(.up) ?? false }
        ]
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard design.isReady else { return nil }
        // UIContextMenuInteraction locations are in its attached scroll view.
        let point = scroll.convert(location, to: viewport)
        guard let hit = renderer?.hitTest(point), design.timeline.sections.indices.contains(hit.index) else { return nil }
        let section = design.timeline.sections[hit.index]
        let favorites = design.bookmarks(in: section)
        followsPlayback = false
        return UIContextMenuConfiguration(identifier: NSNumber(value: hit.index), previewProvider: nil) { [weak self] _ in
            guard let self else { return UIMenu(children: []) }
            var actions: [UIMenuElement] = [UIAction(title: "Play section", image: UIImage(systemName: "play.fill")) { [weak self] _ in self?.seek(section.start) }]
            for favorite in favorites {
                actions.append(UIAction(title: "Play favourite at \(experimentTimestamp(favorite.timestamp))", image: UIImage(systemName: "heart.fill")) { [weak self] _ in self?.seek(favorite.timestamp) })
                actions.append(UIAction(title: "Remove favourite at \(experimentTimestamp(favorite.timestamp))", image: UIImage(systemName: "heart.slash"), attributes: .destructive) { [weak self] _ in self?.design.onDeleteBookmark(favorite) })
            }
            return UIMenu(children: actions)
        }
    }
}
