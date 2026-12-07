#!/usr/bin/env python3
"""Exercise production audio intent and video restore callbacks with a deterministic scheduler.

No UIKit, playback, network, or app data. This verifies callback ordering and
selection intent; normal-launch UI review remains a separate acceptance step.
"""
from pathlib import Path
import hashlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source_path = root / "Cue/VideoPlayerView.swift"
source = source_path.read_text().split("// ShimmerView struct removed", 1)[0]
state_source = (root / "Cue/PlaybackStateManager.swift").read_text()
audio_source = (root / "Cue/AudioTabView.swift").read_text()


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
    for name in ("selectVideo(", "restoreVideoPlayback(")
)
audio_methods = "\n".join(
    declaration(audio_source, "    private func " + name).replace("private func ", "func ", 1)
    for name in ("selectFile(", "restorePlaybackIfRequested(", "restorePlayback(")
)
assert ".onAppear {\n            // Continue" in audio_source
assert audio_source.count("restorePlaybackIfRequested()") >= 4
state_types = "\n".join(
    declaration(state_source, marker)
    for marker in ("enum PlaybackSource:", "struct PlaybackState:")
)
fixture = r'''
import Foundation

STATE_TYPES

final class ManualQueue {
    var callbacks: [() -> Void] = []
    func asyncAfter(deadline: DispatchTime, execute: @escaping () -> Void) {
        callbacks.append(execute)
    }
    func run(_ index: Int) { callbacks[index]() }
    func reset() { callbacks = [] }
}
enum DispatchQueue { static let main = ManualQueue() }
struct VideoItem {
    let id: String
    let assetIdentifier: String?
    var name: String { id }
}
final class ViewModel {
    var videos = [
        VideoItem(id: "catalog:old", assetIdentifier: nil),
        VideoItem(id: "catalog:new", assetIdentifier: nil),
        VideoItem(id: "legacy", assetIdentifier: "photos:original")
    ]
}
final class Harness {
    let viewModel = ViewModel()
    var selectedVideo: VideoItem?
    var pendingRestorationID: UUID?
    var restoredState: PlaybackState?
    var shouldRestorePlayback = true
    var showPlusButton = true
    METHODS
}
struct AudioFile { let id: String; var title: String { id } }
final class AudioService { var audioFiles = [AudioFile(id: "catalog:available")] }
final class AudioHarness {
    let service = AudioService()
    var selectedFile: AudioFile?
    var restoredState: PlaybackState?
    var shouldRestorePlayback = true
    AUDIO_METHODS
}
var checks = 0
func expect(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    precondition(value(), message)
}
func state(_ id: String = "catalog:old", position: Double = 1234, playing: Bool = true, timestamp: Double = 10) -> PlaybackState {
    PlaybackState(source: .video, identifier: id, position: position,
                  timestamp: Date(timeIntervalSince1970: timestamp), wasPlaying: playing,
                  videoURL: nil, soundcloudTrackData: nil)
}
func queued(_ value: PlaybackState = state()) -> Harness {
    DispatchQueue.main.reset()
    let h = Harness()
    h.restoredState = value
    h.restoreVideoPlayback(state: value)
    return h
}

let normal = queued()
expect(normal.selectedVideo == nil && !normal.shouldRestorePlayback, "Restore consumes the request before scheduling")
DispatchQueue.main.run(0)
expect(normal.selectedVideo?.id == "catalog:old" && !normal.showPlusButton, "Unchanged ordinary restore opens the matching player")
expect(normal.pendingRestorationID == nil && normal.restoredState?.position == 1234, "Successful restore consumes only its callback and retains seek state")

let deepLink = queued()
deepLink.restoredState = nil
deepLink.shouldRestorePlayback = false
DispatchQueue.main.run(0)
expect(deepLink.selectedVideo == nil && deepLink.showPlusButton, "Clearing restoration for a deep link prevents hidden old playback")

let selection = queued()
selection.selectVideo(selection.viewModel.videos[1])
DispatchQueue.main.run(0)
expect(selection.selectedVideo?.id == "catalog:new", "Explicit selection wins over a delayed old restore")
expect(selection.restoredState == nil && selection.pendingRestorationID == nil, "Explicit selection clears old restoration intent")

let dismissed = queued()
dismissed.selectVideo(dismissed.viewModel.videos[1])
dismissed.selectVideo(nil)
DispatchQueue.main.run(0)
expect(dismissed.selectedVideo == nil, "Selecting then dismissing cannot revive the earlier queued player")

let sameSelection = queued()
sameSelection.selectVideo(sameSelection.viewModel.videos[0])
DispatchQueue.main.run(0)
expect(sameSelection.selectedVideo?.id == "catalog:old" && sameSelection.showPlusButton, "Explicit selection of the same item still cancels the stale callback")

let replacement = queued()
replacement.restoredState = state("catalog:new")
replacement.shouldRestorePlayback = true
replacement.restoreVideoPlayback(state: replacement.restoredState!)
let latestToken = replacement.pendingRestorationID
DispatchQueue.main.run(0)
expect(replacement.selectedVideo == nil && replacement.pendingRestorationID == latestToken, "Earlier callback cannot consume a newer restore request")
DispatchQueue.main.run(1)
expect(replacement.selectedVideo?.id == "catalog:new", "Newest requested restore remains functional")

let sameStateRequest = queued()
sameStateRequest.restoreVideoPlayback(state: sameStateRequest.restoredState!)
DispatchQueue.main.run(0)
expect(sameStateRequest.selectedVideo == nil, "Request identity distinguishes repeated restores of identical state")
DispatchQueue.main.run(1)
expect(sameStateRequest.selectedVideo?.id == "catalog:old", "Latest identical-state restore can complete")

for changed in [state("catalog:new"), state(position: 1800), state(playing: false), state(timestamp: 11)] {
    let h = queued()
    h.restoredState = changed
    DispatchQueue.main.run(0)
    expect(h.selectedVideo == nil, "Changed target, position, play intent, or timestamp invalidates queued restore")
}

let changedSelection = queued()
changedSelection.selectedVideo = changedSelection.viewModel.videos[1]
DispatchQueue.main.run(0)
expect(changedSelection.selectedVideo?.id == "catalog:new", "A changed selection also guards callers outside the selection helper")

let unavailable = queued(state("catalog:pending"))
expect(unavailable.shouldRestorePlayback && DispatchQueue.main.callbacks.isEmpty, "Unavailable catalog item keeps restoration pending for library arrival")
unavailable.viewModel.videos.append(VideoItem(id: "catalog:pending", assetIdentifier: nil))
unavailable.restoreVideoPlayback(state: unavailable.restoredState!)
DispatchQueue.main.run(0)
expect(unavailable.selectedVideo?.id == "catalog:pending", "Catalog arrival can fulfill an unchanged pending restore")

let legacy = queued(state("photos:original"))
DispatchQueue.main.run(0)
expect(legacy.selectedVideo?.id == "legacy", "Existing Photos asset identity restoration is preserved")
let missingLegacy = queued(state("photos:missing"))
expect(!missingLegacy.shouldRestorePlayback && DispatchQueue.main.callbacks.isEmpty, "Missing legacy asset consumes its unavailable request")
let audioState = PlaybackState(source: .audioFile, identifier: "catalog:available", position: 55,
    timestamp: Date(), wasPlaying: false, videoURL: nil, soundcloudTrackData: nil)
let coldAudio = AudioHarness()
coldAudio.restoredState = audioState
coldAudio.restorePlaybackIfRequested() // Same production entry as lazy tab onAppear.
expect(coldAudio.selectedFile?.id == "catalog:available" && !coldAudio.shouldRestorePlayback, "Cold audio tab consumes existing Continue intent")
expect(coldAudio.restoredState?.position == 55 && coldAudio.restoredState?.wasPlaying == false, "Audio continuation retains seek and paused intent")
coldAudio.selectFile(nil)
coldAudio.restorePlaybackIfRequested()
expect(coldAudio.selectedFile == nil, "Audio dismissal cannot revive consumed Continue")
let pendingAudio = AudioHarness()
pendingAudio.restoredState = PlaybackState(source: .audioFile, identifier: "catalog:pending", position: 10,
    timestamp: Date(), wasPlaying: true, videoURL: nil, soundcloudTrackData: nil)
pendingAudio.restorePlaybackIfRequested()
expect(pendingAudio.shouldRestorePlayback && pendingAudio.selectedFile == nil, "Unresolved catalog audio waits for metadata")
pendingAudio.selectFile(pendingAudio.service.audioFiles[0])
pendingAudio.service.audioFiles.append(AudioFile(id: "catalog:pending"))
pendingAudio.restorePlaybackIfRequested()
expect(pendingAudio.selectedFile?.id == "catalog:available", "Later catalog arrival cannot override newer explicit audio selection")
expect(pendingAudio.restoredState == nil && !pendingAudio.shouldRestorePlayback, "Explicit audio choice cancels old restore intent")
print("Playback restoration: \(checks) intent and callback-order checks passed")
'''.replace("STATE_TYPES", state_types).replace("AUDIO_METHODS", audio_methods).replace("METHODS", methods)

print("SHA256 " + source_path.name + " " + hashlib.sha256(source_path.read_bytes()).hexdigest(), flush=True)
with tempfile.TemporaryDirectory(prefix="cue-playback-restore-") as directory:
    main = Path(directory) / "main.swift"
    binary = Path(directory) / "verify"
    main.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-default-isolation", "MainActor", str(main), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
