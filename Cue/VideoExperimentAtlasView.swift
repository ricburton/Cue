import SwiftUI
import UIKit

/// A whole-mix map that can be inspected with native pinch, pan, and zoom controls.
/// Its content is the same five-minute sections and bookmark actions as the other designs.
struct VideoExperimentAtlasView: View {
    let context: VideoExperimentDesignContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewport = AtlasViewport()
    @State private var command = AtlasCommand()

    var body: some View {
        GeometryReader { geometry in
            let map = AtlasMapLayout(
                count: context.timeline.sections.count,
                viewport: CGSize(width: max(1, geometry.size.width - 24), height: max(1, geometry.size.height - 64))
            )
            VStack(spacing: 4) {
                AtlasZoomView(
                    design: context,
                    map: map,
                    command: command,
                    reduceMotion: reduceMotion,
                    onViewport: { viewport = $0 }
                )
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .accessibilityIdentifier("experiment.atlas.map")

                HStack(spacing: 2) {
                    control("minus.magnifyingglass", label: "Zoom out", action: .zoomOut)
                        .disabled(viewport.zoom <= 1.01)
                    control("plus.magnifyingglass", label: "Zoom in", action: .zoomIn)
                        .disabled(viewport.zoom >= 3.95)
                    Spacer(minLength: 8)
                    AtlasLocator(context: context, map: map, viewport: viewport)
                        .frame(width: 78, height: 36)
                        .opacity(viewport.zoom > 1.01 ? 1 : 0)
                        .accessibilityHidden(true)
                    Spacer(minLength: 8)
                    control("location", label: "Find playing section", action: .locate)
                        .disabled(context.activeIndex == nil)
                    control("arrow.up.left.and.arrow.down.right", label: "Show whole mix", action: .fit)
                }
                .frame(height: 48)
                .padding(.horizontal, 4)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .background(Color(uiColor: .systemBackground))
        .disabled(!context.isReady)
    }

    private func control(_ icon: String, label: String, action: AtlasCommand.Action) -> some View {
        Button {
            command = AtlasCommand(sequence: command.sequence + 1, action: action)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
        .accessibilityIdentifier("experiment.atlas.\(action.rawValue)")
    }
}

private struct AtlasViewport: Equatable {
    var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
    /// Magnification relative to the size which fits the entire map.
    var zoom: CGFloat = 1
}

private struct AtlasCommand: Equatable {
    enum Action: String { case zoomIn, zoomOut, locate, fit }
    var sequence = 0
    var action: Action = .fit
}

/// Map coordinates stay constant while UIKit scales the complete surface.
private struct AtlasMapLayout: Equatable {
    let count: Int
    let columns: Int
    let rows: Int
    let cardWidth: CGFloat = 100
    let cardHeight: CGFloat = 100 / 1.4
    let gap: CGFloat = 9
    let padding: CGFloat = 7

    init(count: Int, viewport: CGSize) {
        self.count = count
        let aspect = max(0.4, min(4, viewport.width / max(1, viewport.height)))
        columns = max(1, min(max(1, count), Int(ceil(sqrt(Double(max(1, count)) * Double(aspect) / 1.4)))))
        rows = max(1, Int(ceil(Double(count) / Double(columns))))
    }

    var size: CGSize {
        CGSize(
            width: CGFloat(columns) * cardWidth + CGFloat(columns - 1) * gap + padding * 2,
            height: CGFloat(rows) * cardHeight + CGFloat(rows - 1) * gap + padding * 2
        )
    }

    func frame(for index: Int) -> CGRect {
        CGRect(
            x: padding + CGFloat(index % columns) * (cardWidth + gap),
            y: padding + CGFloat(index / columns) * (cardHeight + gap),
            width: cardWidth,
            height: cardHeight
        )
    }
}

private struct AtlasMap: View {
    let context: VideoExperimentDesignContext
    let layout: AtlasMapLayout

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(context.timeline.sections) { section in
                let frame = layout.frame(for: section.index)
                VideoExperimentThumbnailCard(context: context, section: section, cornerRadius: 11)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height)
    }
}

private struct AtlasLocator: View {
    let context: VideoExperimentDesignContext
    let map: AtlasMapLayout
    let viewport: AtlasViewport

    var body: some View {
        Canvas { drawing, size in
            let scale = min(size.width / map.size.width, size.height / map.size.height)
            let offset = CGPoint(x: (size.width - map.size.width * scale) / 2, y: (size.height - map.size.height * scale) / 2)
            for section in context.timeline.sections {
                let frame = map.frame(for: section.index)
                let rect = CGRect(x: offset.x + frame.minX * scale, y: offset.y + frame.minY * scale, width: frame.width * scale, height: frame.height * scale)
                let color: Color = context.activeIndex == section.index ? .accentColor : context.bookmarks(in: section).isEmpty ? .primary.opacity(0.13) : .pink.opacity(0.75)
                drawing.fill(Path(roundedRect: rect, cornerRadius: 1.4), with: .color(color))
            }
            let rect = CGRect(
                x: offset.x + viewport.rect.minX * map.size.width * scale,
                y: offset.y + viewport.rect.minY * map.size.height * scale,
                width: viewport.rect.width * map.size.width * scale,
                height: viewport.rect.height * map.size.height * scale
            )
            drawing.stroke(Path(roundedRect: rect.insetBy(dx: -1, dy: -1), cornerRadius: 3), with: .color(.primary.opacity(viewport.zoom > 1.03 ? 0.6 : 0.2)), lineWidth: 1)
        }
    }
}

private struct AtlasZoomView: UIViewControllerRepresentable {
    let design: VideoExperimentDesignContext
    let map: AtlasMapLayout
    let command: AtlasCommand
    let reduceMotion: Bool
    let onViewport: (AtlasViewport) -> Void

    func makeUIViewController(context: Context) -> AtlasZoomController {
        AtlasZoomController(design: design, map: map, onViewport: onViewport)
    }

    func updateUIViewController(_ controller: AtlasZoomController, context: Context) {
        controller.update(design: design, map: map, command: command, reduceMotion: reduceMotion, onViewport: onViewport)
    }
}

private final class AtlasZoomController: UIViewController, UIScrollViewDelegate {
    private let scrollView = UIScrollView()
    private let hosting: UIHostingController<AtlasMap>
    private var design: VideoExperimentDesignContext
    private var map: AtlasMapLayout
    private var onViewport: (AtlasViewport) -> Void
    private var lastCommand = 0
    private var lastBounds = CGSize.zero
    private var lastViewport = AtlasViewport()
    private var needsFit = true
    private var reduceMotion = false

    init(design: VideoExperimentDesignContext, map: AtlasMapLayout, onViewport: @escaping (AtlasViewport) -> Void) {
        self.design = design
        self.map = map
        self.onViewport = onViewport
        hosting = UIHostingController(rootView: AtlasMap(context: design, layout: map))
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        scrollView.backgroundColor = .clear
        scrollView.delegate = self
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.decelerationRate = .fast
        scrollView.isUserInteractionEnabled = design.isReady
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.accessibilityIdentifier = "experiment.atlas.viewport"
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        addChild(hosting)
        hosting.view.backgroundColor = .clear
        scrollView.addSubview(hosting.view)
        hosting.didMove(toParent: self)
        sizeMap()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = scrollView.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        if needsFit || lastBounds != size {
            lastBounds = size
            needsFit = false
            let fit = min(size.width / map.size.width, size.height / map.size.height)
            scrollView.minimumZoomScale = fit
            scrollView.maximumZoomScale = fit * 4
            scrollView.setZoomScale(fit, animated: false)
            centreMap()
        }
        publishViewport()
    }

    func update(design: VideoExperimentDesignContext, map: AtlasMapLayout, command: AtlasCommand, reduceMotion: Bool, onViewport: @escaping (AtlasViewport) -> Void) {
        self.onViewport = onViewport
        self.reduceMotion = reduceMotion
        let mapChanged = self.map != map || self.design.video.id != design.video.id
        let imageStateChanged = self.design.video.imageSource.contentIdentifier != design.video.imageSource.contentIdentifier
            || self.design.currentTime != design.currentTime
            || self.design.duration != design.duration
            || self.design.bookmarks != design.bookmarks
            || self.design.isReady != design.isReady
        self.design = design
        self.map = map
        scrollView.isUserInteractionEnabled = design.isReady
        if mapChanged || imageStateChanged {
            hosting.rootView = AtlasMap(context: design, layout: map)
        }
        if mapChanged {
            needsFit = true
            if isViewLoaded {
                // Reset the transform before assigning a new unscaled map frame.
                // Very long mixes can have a maximum fitted zoom below one.
                scrollView.minimumZoomScale = min(scrollView.minimumZoomScale, 1)
                scrollView.maximumZoomScale = max(scrollView.maximumZoomScale, 1)
                scrollView.setZoomScale(1, animated: false)
                sizeMap()
                view.setNeedsLayout()
            }
        }
        if command.sequence != lastCommand {
            lastCommand = command.sequence
            run(command.action)
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { hosting.view }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centreMap()
        publishViewport()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { publishViewport() }

    private func sizeMap() {
        hosting.view.frame = CGRect(origin: .zero, size: map.size)
        scrollView.contentSize = map.size
    }

    private func centreMap() {
        let width = max(0, (scrollView.bounds.width - map.size.width * scrollView.zoomScale) / 2)
        let height = max(0, (scrollView.bounds.height - map.size.height * scrollView.zoomScale) / 2)
        let insets = UIEdgeInsets(top: height, left: width, bottom: height, right: width)
        if scrollView.contentInset != insets { scrollView.contentInset = insets }
    }

    private func run(_ action: AtlasCommand.Action) {
        guard isViewLoaded, scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
        let fit = scrollView.minimumZoomScale
        let visible = hosting.view.convert(scrollView.bounds, from: scrollView)
        var center = CGPoint(x: visible.midX, y: visible.midY)
        let target: CGFloat
        switch action {
        case .fit:
            target = fit
            center = CGPoint(x: map.size.width / 2, y: map.size.height / 2)
        case .zoomIn:
            target = min(scrollView.maximumZoomScale, scrollView.zoomScale * 1.55)
        case .zoomOut:
            target = max(fit, scrollView.zoomScale / 1.55)
        case .locate:
            guard let index = design.activeIndex else { return }
            let frame = map.frame(for: index)
            center = CGPoint(x: frame.midX, y: frame.midY)
            target = min(scrollView.maximumZoomScale, max(scrollView.zoomScale, fit * 2))
        }
        let size = CGSize(width: scrollView.bounds.width / target, height: scrollView.bounds.height / target)
        let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        scrollView.zoom(to: rect, animated: !reduceMotion)
    }

    private func publishViewport() {
        guard isViewLoaded, hosting.view.bounds.width > 0, hosting.view.bounds.height > 0, scrollView.minimumZoomScale > 0 else { return }
        let visible = hosting.view.convert(scrollView.bounds, from: scrollView).intersection(hosting.view.bounds)
        guard !visible.isNull else { return }
        let viewport = AtlasViewport(
            rect: CGRect(x: visible.minX / map.size.width, y: visible.minY / map.size.height, width: visible.width / map.size.width, height: visible.height / map.size.height),
            zoom: scrollView.zoomScale / scrollView.minimumZoomScale
        )
        guard viewport != lastViewport else { return }
        lastViewport = viewport
        // Scroll delegates can run during a representable update or layout.
        // Delivering the value next run loop keeps SwiftUI state outside that pass.
        DispatchQueue.main.async { [weak self] in self?.onViewport(viewport) }
    }
}
