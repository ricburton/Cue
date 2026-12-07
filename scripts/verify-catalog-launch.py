#!/usr/bin/env python3
"""Run production launch-intent methods with isolated state and deterministic ordering."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Cue/ContentView.swift").read_text()
state_source = (root / "Cue/PlaybackStateManager.swift").read_text()


def declaration(text, marker):
    start = text.index(marker)
    cursor = text.index("{", start) + 1
    depth = 1
    while depth:
        depth += (text[cursor] == "{") - (text[cursor] == "}")
        cursor += 1
    return text[start:cursor]


methods = "\n".join(
    declaration(source, "    private func " + name).replace("private func ", "func ", 1)
    for name in ("prepareLastPlaybackState(", "cancelPendingRestoration(",
                 "handleTabSelection(", "resumeLastPlayback(")
)
types = "\n".join(declaration(state_source, marker)
                  for marker in ("enum PlaybackSource:", "struct PlaybackState:"))
fixture = r'''
import Foundation
STATE_TYPES
final class MediaCatalogStore {
    static let shared = MediaCatalogStore()
    var requestedPlaybackID: String?
}
final class PlaybackStateManager {
    static let shared = PlaybackStateManager()
    var stored: PlaybackState?
    func getLastPlaybackState() -> PlaybackState? { stored }
}
final class Harness {
    var didPrepareLaunch = false
    var selectedTab = 5
    var shouldRestorePlayback = false
    var restoredState: PlaybackState?
    var resumeState: PlaybackState?
    var isVideoTabInitialized = true
    METHODS
}
var checks = 0
func expect(_ condition: Bool, _ message: String) {
    precondition(condition, message)
    checks += 1
}
func state(_ source: PlaybackSource = .video) -> PlaybackState {
    PlaybackState(source: source, identifier: "catalog:old", position: 321,
                  timestamp: Date(timeIntervalSince1970: 100), wasPlaying: true,
                  videoURL: nil, soundcloudTrackData: nil)
}
let persisted = state()
PlaybackStateManager.shared.stored = persisted
let launch = Harness()
launch.prepareLastPlaybackState()
expect(launch.selectedTab == 5 && !launch.shouldRestorePlayback, "Ordinary launch stays in Library")
expect(launch.resumeState?.position == 321, "Continuation preserves prior exact position")
expect(PlaybackStateManager.shared.stored?.position == 321, "Launch does not rewrite persisted state")
MediaCatalogStore.shared.requestedPlaybackID = "unresolved-A"
launch.cancelPendingRestoration()
expect(MediaCatalogStore.shared.requestedPlaybackID == nil, "Manual selection B cancels unresolved older link A")
expect(launch.resumeState == nil && launch.restoredState == nil && !launch.shouldRestorePlayback,
       "New selection clears every in-memory old restoration intent")
launch.prepareLastPlaybackState()
expect(launch.resumeState == nil, "Later appearance cannot revive cleared launch intent")

let earlyLink = Harness()
earlyLink.cancelPendingRestoration()
MediaCatalogStore.shared.requestedPlaybackID = "new-link"
earlyLink.prepareLastPlaybackState()
expect(earlyLink.resumeState == nil && MediaCatalogStore.shared.requestedPlaybackID == "new-link",
       "Deep link before appearance wins over old stored playback")

for (source, tab) in [(PlaybackSource.video, 2), (.audioFile, 3)] {
    PlaybackStateManager.shared.stored = state(source)
    let resume = Harness()
    resume.prepareLastPlaybackState()
    MediaCatalogStore.shared.requestedPlaybackID = "unresolved-A"
    resume.resumeLastPlayback()
    resume.handleTabSelection(tab)
    expect(resume.selectedTab == tab && resume.shouldRestorePlayback, "Continue routes to matching existing player")
    expect(resume.restoredState?.position == 321 && resume.resumeState == nil,
           "Continue retains seek state and consumes suggestion exactly once")
    expect(MediaCatalogStore.shared.requestedPlaybackID == nil, "Continue supersedes unresolved older link")
    resume.handleTabSelection(5)
    expect(resume.restoredState == nil && !resume.shouldRestorePlayback,
           "Later navigation away cancels unresolved Continue without a stale callback")
}
for tab in [2, 3, 4] {
    let browse = Harness()
    browse.prepareLastPlaybackState()
    MediaCatalogStore.shared.requestedPlaybackID = "unresolved-A"
    browse.handleTabSelection(tab)
    expect(browse.resumeState == nil && MediaCatalogStore.shared.requestedPlaybackID == nil,
           "Navigating away from Library supersedes stale continuation and unresolved links")
}
expect(PlaybackStateManager.shared.stored?.position == 321, "All intent changes preserve persisted seek state")
print("PASS: \(checks) production launch intent checks (normal landing, continuation, late links, tab precedence).")
'''.replace("STATE_TYPES", types).replace("METHODS", methods)
with tempfile.TemporaryDirectory(prefix="cue-catalog-launch-") as directory:
    swift = Path(directory) / "main.swift"
    executable = Path(directory) / "launch-checks"
    swift.write_text(fixture)
    subprocess.run(["swiftc", str(swift), "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True)
