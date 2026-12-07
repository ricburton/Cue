#!/usr/bin/env python3
"""Run the production loading-state transition against delayed/stale item states."""
from pathlib import Path
import subprocess
import tempfile

source = Path('Cue/VideoPlayerView.swift').read_text()
start = source.index('    private func handlePlayerStatusChange(')
end = source.index('    private func setupPreparedPlayer()', start)
method = source[start:end].replace('private func', 'func', 1)
fixture = r'''
import Foundation
final class AVPlayerItem {
    enum Status { case unknown, readyToPlay, failed }
    var status = Status.unknown
    var error: Error?
}
final class Harness {
    var isVisible = true
    var playerItem: AVPlayerItem?
    var isLoadingVideo = true
    var loadingError: String?
    var seekError: String?
    var readyUpdates = 0
    func updateNowPlayingInfo() { readyUpdates += 1 }
    METHOD
}
let h = Harness(), first = AVPlayerItem(), replacement = AVPlayerItem()
h.playerItem = first
h.handlePlayerStatusChange(first)
precondition(h.isLoadingVideo && h.loadingError == nil)
first.status = .readyToPlay
h.handlePlayerStatusChange(first)
precondition(!h.isLoadingVideo && h.loadingError == nil && h.readyUpdates == 1)
first.status = .failed
first.error = NSError(domain: "Fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Video unavailable"])
h.handlePlayerStatusChange(first)
precondition(!h.isLoadingVideo && h.loadingError == "Video unavailable")
h.playerItem = replacement
h.loadingError = nil
h.handlePlayerStatusChange(replacement)
precondition(h.isLoadingVideo)
h.handlePlayerStatusChange(first)
precondition(h.isLoadingVideo && h.loadingError == nil, "Obsolete failure poisoned replacement")
replacement.status = .readyToPlay
h.handlePlayerStatusChange(replacement)
precondition(!h.isLoadingVideo && h.readyUpdates == 2)
h.isVisible = false
replacement.status = .failed
h.handlePlayerStatusChange(replacement)
precondition(h.loadingError == nil, "Hidden player changed view state")
h.isVisible = true
h.seekError = "Preparation deadline"
h.loadingError = "Preparation deadline"
h.isLoadingVideo = false
replacement.status = .readyToPlay
h.handlePlayerStatusChange(replacement)
precondition(h.loadingError == "Preparation deadline" && !h.isLoadingVideo, "Late readiness cleared an expired preparation's failure")
print("PASS: loading waits for readiness; failure is visible; replacement and hidden views reject stale status")
'''.replace('METHOD', method)
with tempfile.TemporaryDirectory() as directory:
    swift, binary = Path(directory)/'verify.swift', Path(directory)/'verify'
    swift.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', str(swift), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
