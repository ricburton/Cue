#!/usr/bin/env python3
"""Execute both production video-selection gates with controlled discovery timing."""
from pathlib import Path
import subprocess
import tempfile

source = Path('Cue/VideoPlayerView.swift').read_text()
fixture = r'''
import Foundation
struct Item {}
struct Video { var catalogItem: Item? = Item() }
@MainActor final class CatalogMediaTransfer {
    static let shared = CatalogMediaTransfer()
    var local = false
    func localURL(for item: Item) -> URL? { local ? URL(fileURLWithPath: "/existing.mov") : nil }
}
@MainActor final class CatalogLocalVideos {
    static let shared = CatalogLocalVideos()
    var callbacks: [CheckedContinuation<URL?, Never>] = []
    func check(_ item: Item) async -> URL? { await withCheckedContinuation { callbacks.append($0) } }
    func complete() { let pending = callbacks; callbacks = []; for callback in pending { callback.resume(returning: nil) } }
}
@MainActor final class Harness {
    var video = Video()
    var isVisible = true
    var preparationGeneration = UUID()
    var setupGeneration = UUID()
    var catalogPreparationTask: Task<Void, Never>?
    var retrySeekPosition: Double?
    var prepared = 0
    var observedRetry = 0
    func beginVideoPreparation() { catalogPreparationTask?.cancel(); catalogPreparationTask = nil; preparationGeneration = UUID() }
    // Reopen transfer is covered by the production preparation/request verifier.
    func restoreBackgroundVideoRequest() {}
    func setupPreparedPlayer() { prepared += 1 }
    func observeCatalogRetryReadiness() { observedRetry += 1 }
    METHOD
}
@main struct Test {
    @MainActor static func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        preconditionFailure("Discovery callback did not arrive")
    }
    @MainActor static func main() async {
        let h = Harness(), local = CatalogLocalVideos.shared
        h.setupPlayer()
        await waitFor { local.callbacks.count == 1 }
        precondition(h.prepared == 0, "Started player/download before discovery")
        local.complete()
        await waitFor { h.prepared == 1 }
        h.setupPlayer()
        await waitFor { local.callbacks.count == 1 }
        h.catalogPreparationTask?.cancel()
        local.complete()
        try? await Task.sleep(for: .milliseconds(5))
        precondition(h.prepared == 1, "Dismissed selection started playback")
        h.retrySeekPosition = 42
        h.setupPlayer()
        await waitFor { local.callbacks.count == 1 }
        local.complete()
        await waitFor { h.prepared == 2 }
        precondition(h.observedRetry == 1, "Asynchronous Retry lost readiness observation")
        CatalogMediaTransfer.shared.local = true
        h.setupPlayer()
        precondition(h.prepared == 3 && local.callbacks.isEmpty, "Verified local file did not open directly")
        print("PASS: waits for discovery, ignores canceled selection, preserves asynchronous Retry, opens local directly")
    }
}
'''
for view in ('VideoPlayerExpandedView', 'VideoPlayerDetailView'):
    body = source.split(f'struct {view}: View {{', 1)[1]
    start = body.index('    private func setupPlayer()')
    end = body.index('{', start) + 1
    depth = 1
    while depth:
        depth += (body[end] == '{') - (body[end] == '}')
        end += 1
    helper_start = body.index('    private func canCompleteVideoPreparation(')
    helper_end = body.index('\n    }', helper_start) + len('\n    }')
    helper = body[helper_start:helper_end].replace('private func', 'func', 1)
    method = helper + '\n' + body[start:end].replace('private func', 'func', 1)
    with tempfile.TemporaryDirectory() as directory:
        swift, binary = Path(directory)/'verify.swift', Path(directory)/'verify'
        swift.write_text(fixture.replace('METHOD', method))
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', str(swift), '-o', str(binary)], check=True)
        subprocess.run([str(binary)], check=True)
        print(view, 'passed', flush=True)
