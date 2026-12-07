#!/usr/bin/env python3
"""Execute production Tiles 2 retry methods with deterministic decoder callbacks.

No UIKit, GPU, playback, network, or device access. View geometry and decoding
are fixture boundaries; lifecycle, publisher handling, and task guards are real.
"""
from pathlib import Path
import hashlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Cue/VideoExperimentRollingTilesView.swift").read_text()


def method(marker):
    start = source.index(marker)
    cursor = source.index("{", start) + 1
    depth = 1
    while depth:
        depth += (source[cursor] == "{") - (source[cursor] == "}")
        cursor += 1
    return source[start:cursor].replace("private func ", "func ", 1)


methods = "\n".join(method(marker) for marker in [
    "    func update(", "    func stop()", "    private func observeSavedFrames()",
    "    private func retryFailedFrames()", "    private func refresh()",
])
assert "observeSavedFrames()" in method("    override func loadView()")

fixture = r'''
import Foundation
import Combine

struct Image: Sendable { let label: String }
struct Video { let id: String; let imageSource: VideoImageSource; let thumbnail: Image? = nil }
struct Section { let start: Double; let end: Double }
struct Timeline { var sections = (0..<3).map { Section(start: Double($0 * 10), end: Double($0 * 10 + 10)) } }
struct VideoExperimentDesignContext {
    var video: Video
    var timeline = Timeline()
    var activeIndex: Int? = nil
    var isReady: Bool
}
struct VideoExperimentRollGrid {
    let width: Double; let height: Double; let count: Int
    var wanted: Set<Int> = [0, 1, 2]
    func indices(offset: Double, span: Double, extraRows: Int) -> [Int] { wanted.sorted() }
    func centeredOffset(for index: Int) -> Double { 0 }
}
struct VideoExperimentRollGeometry {
    let width: Double; let height: Double; let reducedMotion: Bool
    var visibleSourceHalfSpan: Double { 1 }
}
final class View {
    var accessibilityElements: [Int]? = []
    func setNeedsLayout() {}
}
final class Scroll {
    var delegate: Int? = 1
    var isUserInteractionEnabled = false
    var contentOffset = CGPoint(x: 0, y: 0)
    func setContentOffset(_ point: CGPoint, animated: Bool) { contentOffset = point }
}
final class Metal { var delegate: Int? = 1 }
final class Renderer {
    var context: VideoExperimentDesignContext?
    var reducedMotion = false
    var offset = 0.0
    var onRendered: (() -> Void)?
    var images: [Int: Image] = [:]
    func invalidateInteraction() {}
    func invalidate() {}
    func setPlaceholder(_ image: Image?) { images.removeAll() }
    func retainImages(_ wanted: Set<Int>) { images = images.filter { wanted.contains($0.key) } }
    func setImage(_ image: Image, index: Int) { images[index] = image }
}
@MainActor
final class CatalogMediaTransfer {
    static let shared = CatalogMediaTransfer()
    @Published var savedItems: [CatalogMediaItem] = []
    var localSHAs = Set<String>()
    var requestedSHAs: [String] = []
    func localURL(for item: CatalogMediaItem) -> URL? {
        requestedSHAs.append(item.sha256)
        return localSHAs.contains(item.sha256) ? URL(fileURLWithPath: "/fixture/verified") : nil
    }
}
actor VideoExperimentFrameCache {
    static let shared = VideoExperimentFrameCache()
    struct Request {
        let source: VideoImageSource
        let index: Int
        let continuation: CheckedContinuation<Image?, Never>
    }
    var requests: [Request] = []
    var completed = Set<Int>()
    // Intentionally ignore task cancellation: tests can deliver old callbacks
    // after replacement, exercising the production consumer's cancellation guard.
    func thumbnail(for source: VideoImageSource, at timestamp: Double) async -> Image? {
        await withCheckedContinuation { continuation in
            requests.append(Request(source: source, index: Int(timestamp / 10), continuation: continuation))
        }
    }
    var count: Int { requests.count }
    func requestNumber(index: Int, occurrence: Int) -> Int {
        requests.indices.filter { requests[$0].index == index }[occurrence]
    }
    func complete(_ request: Int, image: String?) {
        precondition(completed.insert(request).inserted)
        requests[request].continuation.resume(returning: image.map { Image(label: $0) })
    }
    func finishAll() {
        for index in requests.indices where !completed.contains(index) { complete(index, image: nil) }
    }
}
@MainActor
final class Harness {
    var design: VideoExperimentDesignContext
    var reducedMotion = false
    var isViewLoaded = true
    let view = View()
    let viewport = View()
    let scroll = Scroll()
    var metal: Metal? = Metal()
    var renderer: Renderer? = Renderer()
    var grid = VideoExperimentRollGrid(width: 390, height: 700, count: 3)
    var followsPlayback = false
    var prepared = true
    var frameTasks: [Int: Task<Void, Never>] = [:]
    var loaded = Set<Int>()
    var failed = Set<Int>()
    var savedFramesSubscription: AnyCancellable?
    var catalogIsLocallyAvailable = false
    var elements: [Int: Int] = [:]
    var imageGeneration = UUID()
    var recoveryGeneration = UUID()
    init(source: VideoImageSource) {
        design = VideoExperimentDesignContext(video: Video(id: source.assetIdentifier, imageSource: source), isReady: false)
    }
    METHODS
}

@main
struct Checks {
    @MainActor static func main() async {
        var checks = 0
        func expect(_ value: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(value(), message)
        }
        func item(sha: String, id: String = "mix") -> CatalogMediaItem {
            CatalogMediaItem(id: id, kind: .video, title: "Mix", artist: nil, duration: 30,
                             byteSize: 1234, sha256: sha, url: URL(string: "https://example.com/\(sha).mp4")!,
                             artworkURL: nil, mimeType: "video/mp4", fileExtension: "mp4", version: sha)
        }
        func settle() async { for _ in 0..<100 { await Task.yield() } }
        let cache = VideoExperimentFrameCache.shared
        func awaitCount(_ count: Int) async {
            for _ in 0..<10000 {
                if await cache.count >= count { break }
                await Task.yield()
            }
            let actual = await cache.count
            expect(actual == count, "Unexpected request count: \(actual), expected \(count)")
        }
        let original = item(sha: String(repeating: "a", count: 64))
        let replacement = item(sha: String(repeating: "b", count: 64))
        let source = VideoImageSource(assetIdentifier: original.libraryID, catalogItem: original)
        let h = Harness(source: source)
        h.observeSavedFrames()
        h.refresh()
        await awaitCount(3)
        let first0 = await cache.requestNumber(index: 0, occurrence: 0)
        let first1 = await cache.requestNumber(index: 1, occurrence: 0)
        let pending2 = await cache.requestNumber(index: 2, occurrence: 0)
        await cache.complete(first0, image: "retained success")
        await cache.complete(first1, image: nil)
        await settle()
        expect(h.loaded == [0] && h.failed == [1], "Nil must be failed, never successfully loaded")
        for _ in 0..<20 { h.refresh() }
        await settle(); await awaitCount(3)
        expect(h.frameTasks.count == 1, "Ordinary refresh must not retry failures")

        let oldGeneration = h.recoveryGeneration
        var ready = h.design
        ready.isReady = true
        h.update(design: ready, reducedMotion: false)
        await awaitCount(4)
        expect(h.recoveryGeneration != oldGeneration, "Readiness must grant pending attempts a recovery epoch")
        expect(h.loaded == [0] && h.renderer?.images[0]?.label == "retained success", "Recovery retains successful textures")
        let retry1 = await cache.requestNumber(index: 1, occurrence: 1)
        await cache.complete(pending2, image: nil)
        await awaitCount(5)
        let retry2 = await cache.requestNumber(index: 2, occurrence: 1)
        expect(h.frameTasks[2] != nil && !h.failed.contains(2), "Pre-event pending nil gets one fresh request after completion")
        await cache.complete(retry1, image: nil)
        await cache.complete(retry2, image: "new success")
        await settle()
        for _ in 0..<20 { h.update(design: ready, reducedMotion: false) }
        await settle(); await awaitCount(5)
        expect(h.loaded == [0, 2] && h.failed == [1], "Repeated ready updates do not retry")

        let transfer = CatalogMediaTransfer.shared
        transfer.localSHAs.insert(replacement.sha256)
        transfer.savedItems = [replacement]
        await settle(); await awaitCount(5)
        expect(!h.catalogIsLocallyAvailable, "Same ID with wrong SHA cannot enable recovery")
        transfer.savedItems = [original]
        await settle(); await awaitCount(5)
        expect(!h.catalogIsLocallyAvailable, "Metadata alone cannot claim verified local availability")
        transfer.localSHAs.insert(original.sha256)
        // The record can have another publisher ID sharing exactly these bytes.
        let alias = item(sha: original.sha256, id: "same-bytes-alias")
        transfer.savedItems = [alias, replacement]
        await awaitCount(6)
        expect(h.catalogIsLocallyAvailable && transfer.requestedSHAs.last == original.sha256, "Recovery resolves the captured exact content")
        expect(h.loaded == [0, 2] && h.renderer?.images.count == 2, "Local save recovery retains successful textures")
        let localRetry = await cache.requestNumber(index: 1, occurrence: 2)
        await cache.complete(localRetry, image: nil)
        await settle()
        for _ in 0..<20 { transfer.savedItems = [replacement, alias] }
        await settle(); await awaitCount(6)
        expect(h.failed == [1], "Repeated saved/progress events do not retry a failed local decode")

        h.grid.wanted = [0, 2]; h.refresh()
        expect(h.failed.isEmpty, "Leaving the requested range forgets the failure")
        h.grid.wanted = [0, 1, 2]; h.refresh()
        await awaitCount(7)
        let reentry = await cache.requestNumber(index: 1, occurrence: 3)
        await cache.complete(reentry, image: nil)
        await settle()
        expect(h.failed == [1], "Natural row reentry gets one new attempt")

        // Content change rejects a pending old result and observes the current
        // saved snapshot immediately, without waiting for a later publication.
        h.retryFailedFrames()
        await awaitCount(8)
        let pendingOld = await cache.requestNumber(index: 1, occurrence: 4)
        let newSource = VideoImageSource(assetIdentifier: replacement.libraryID, catalogItem: replacement)
        var newDesign = ready
        newDesign.video = Video(id: replacement.libraryID, imageSource: newSource)
        h.update(design: newDesign, reducedMotion: false)
        await awaitCount(11)
        expect(h.catalogIsLocallyAvailable && h.loaded.isEmpty && h.renderer?.images.isEmpty == true, "Changed content resets availability and old pixels")
        await cache.complete(pendingOld, image: "obsolete pixels")
        await settle()
        expect(h.loaded.isEmpty && h.frameTasks.count == 3, "Late old content cannot replace new content tasks")
        for index in 0..<3 {
            let request = await cache.requestNumber(index: index, occurrence: index == 1 ? 5 : index == 2 ? 2 : 1)
            await cache.complete(request, image: nil)
        }
        await settle()
        expect(h.failed == [0, 1, 2], "New content failure state belongs only to its own generation")
        h.retryFailedFrames()
        await awaitCount(14)
        let pendingSaveGeneration = h.recoveryGeneration
        transfer.savedItems = []
        transfer.savedItems = [replacement]
        await settle(); await awaitCount(14)
        expect(h.recoveryGeneration != pendingSaveGeneration, "Local availability recovery marks already-pending attempts without duplicating them")
        let successfulPending = await cache.requestNumber(index: 0, occurrence: 2)
        await cache.complete(successfulPending, image: "pending success")
        await settle()
        expect(h.loaded == [0] && h.renderer?.images[0]?.label == "pending success", "A pending success remains valid across recovery events")
        let stoppedGeneration = h.imageGeneration
        h.stop()
        expect(h.savedFramesSubscription == nil && h.frameTasks.isEmpty && h.imageGeneration != stoppedGeneration, "Stop tears down subscriptions and pending generation")
        transfer.savedItems = []
        transfer.savedItems = [replacement]
        await settle(); await awaitCount(14)
        expect(h.renderer?.context == nil && h.metal?.delegate == nil, "Stop leaves renderer detached")
        await cache.finishAll()
        await settle()
        expect(h.loaded == [0] && h.failed.isEmpty && h.frameTasks.isEmpty, "Late callbacks after stop cannot mutate frame state or restart work")
        print("PASS: \(checks) production Tiles 2 recovery checks: failure suppression, readiness/save events, pending callback rejection, exact-version availability, retained textures, row reentry, content reset, and teardown (stub decoder/view).")
    }
}
'''.replace("METHODS", methods)

with tempfile.TemporaryDirectory(prefix="cue-roll-recovery-") as directory:
    folder = Path(directory)
    swift = folder / "verify.swift"
    binary = folder / "verify"
    swift.write_text(fixture)
    print("SHA256 VideoExperimentRollingTilesView.swift", hashlib.sha256(source.encode()).hexdigest(), flush=True)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library",
                    str(root / "Cue/CatalogMediaItem.swift"), str(root / "Cue/VideoImageSource.swift"),
                    str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=20)
