#!/usr/bin/env python3
"""Execute production video-dismissal handlers with deterministic lifecycle fakes.

No UIKit, playback, network, or app data. This checks gesture routing, retained
player ownership, cancellation, and callback order. Native slide rendering and
physical horizontal scrubbing still require a running-app review.
"""
from pathlib import Path
import hashlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source_path = root / "Cue/VideoPlayerView.swift"
captured = source_path.read_text()
source = captured.split("struct VideoPlayerExpandedView: View {", 1)[1].split(
    "struct VideoPlayerDetailView: View {", 1
)[0]
library_path = root / "Cue/SharedLibraryView.swift"
library = library_path.read_text()


def declaration(text, marker):
    start = text.index(marker)
    cursor = text.index("{", start) + 1
    depth = 1
    while depth:
        depth += (text[cursor] == "{") - (text[cursor] == "}")
        cursor += 1
    return text[start:cursor]


def callback(text, marker, signature):
    captured_callback = declaration(text, marker)
    return signature + " {" + captured_callback.split("{", 1)[1].replace(" value in", "", 1)


# Extract the parent dismissal gesture, not the earlier progress scrubber.
gesture = source[source.index(".statusBar(hidden: !isDismissing)"):]
methods = "\n".join([
    declaration(source, "    private func cancelVideoPreparation(").replace("private func", "func", 1),
    declaration(source, "    private var canSaveVideoPosition:").replace("private var", "var", 1),
    declaration(source, "    private func saveVideoPlaybackState(").replace("private func", "func", 1),
    declaration(source, "    private func dismissUsingSystemTransition(").replace("private func", "func", 1),
    callback(gesture, ".onChanged { value in", "func dragChanged(_ value: DragValue)"),
    callback(gesture, ".onEnded { value in", "func dragEnded(_ value: DragValue)"),
    callback(source, ".onDisappear {", "func disappear()"),
])
# A reference-type fixture needs explicit self inside the captured legacy
# closure; SwiftUI's production value-type view permits the implicit spelling.
methods = methods.replace("onDismiss()", "self.onDismiss()")

# The fixture drives the actual handlers; these checks verify the host wiring
# which cannot be compiled without SwiftUI.
assert "var usesSystemDismissal = false" in source, "Other presentation hosts retain their default route"
assert "usesSystemDismissal: true" in library, "Library must select native cover dismissal"
assert ".fullScreenCover(item: $selectedItem)" in library
assert "onDismiss: { selectedItem = nil }" in library
assert captured.count("usesSystemDismissal: true") == 0, "Legacy video hosts must not opt into native cover removal"
assert declaration(source, ".onReceive(CatalogMediaTransfer.shared.$states)").split("if let item", 1)[0].find(
    "guard !dismissalRequested else { return }"
) >= 0, "Late transfer updates cannot retry a closing player"

fixture = r'''
import Foundation

struct DragValue {
    let translation: CGSize
    init(_ x: Double, _ y: Double) { translation = CGSize(width: x, height: y) }
}
struct Animation {
    static func easeIn(duration: Double) -> Animation { Animation() }
    static func easeOut(duration: Double) -> Animation { Animation() }
}
var animationCalls = 0
func withAnimation(_ animation: Animation, _ action: () -> Void) {
    animationCalls += 1
    action()
}
final class ManualQueue {
    var callbacks: [() -> Void] = []
    func asyncAfter(deadline: DispatchTime, execute: @escaping () -> Void) { callbacks.append(execute) }
    func drain() { let pending = callbacks; callbacks = []; pending.forEach { $0() } }
}
enum DispatchQueue { static let main = ManualQueue() }
final class PendingTask { var canceled = false; func cancel() { canceled = true } }
final class Observation { var invalidated = false; func invalidate() { invalidated = true } }
final class Item { enum Status { case readyToPlay }; let status = Status.readyToPlay; let frame = "retained video frame"; var cancellations = 0; func cancelPendingSeeks() { cancellations += 1 } }
final class AVPlayer {
    var currentItem: Item? = Item()
    var pauseCalls = 0
    func pause() { pauseCalls += 1 }
}
enum AVAudioSession {
    static let interruptionNotification = Notification.Name("fixture.interruption")
    static let routeChangeNotification = Notification.Name("fixture.route")
}
final class NotificationObserverBag {
    var removeAllCalls = 0
    func removeAll() { removeAllCalls += 1 }
}
final class PlaybackStateManager {
    static let shared = PlaybackStateManager()
    func saveVideoPlayback(assetIdentifier: String, position: Double, isPlaying: Bool) {}
    func saveImmediately() {}
}
final class Harness {
    var usesSystemDismissal = true
    var dismissalRequested = false
    var isDismissing = false
    var opacityWrites = 0
    var playerOpacity = 1.0 { didSet { opacityWrites += 1 } }
    var isVisible = true
    var player: AVPlayer? = AVPlayer()
    var catalogPreparationTask: PendingTask? = PendingTask()
    var setupTask: PendingTask? = PendingTask()
    var preparationGeneration = UUID()
    var preparationWatchdog: PendingTask? = PendingTask()
    var setupGeneration = UUID()
    var seekGeneration = UUID()
    var retryGeneration = UUID()
    var seekWatchdog: PendingTask? = PendingTask()
    var seekError: String?
    var isSeeking = false
    var isDragging = false
    var retryStatusObserver: Observation? = Observation()
    var retrySeekPosition: Double? = 1234
    var wasPlayingBeforeBackground = true
    var userIntentionallyPaused = false
    var isPlaying = true
    var isExperiment = false
    let sessionObservers = NotificationObserverBag()
    let assetIdentifier = "catalog:fixture"
    let currentTime = 1234.0
    var dismissCalls = 0
    var teardownCalls = 0
    var frameAtDismiss: String?
    var onDismissHook: (() -> Void)?
    func onDismiss() {
        dismissCalls += 1
        frameAtDismiss = player?.currentItem?.frame
        onDismissHook?()
    }
    // AVFoundation teardown is a fixture boundary; the actual onDisappear
    // handler below determines when it is invoked.
    func stopPlayerImmediately() {
        teardownCalls += 1
        player?.currentItem = nil
        player = nil
    }
    METHODS
}
var checks = 0
func expect(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    precondition(value(), message)
}

let native = Harness()
let player = native.player!
let item = player.currentItem!
let preparation = native.catalogPreparationTask!
let setup = native.setupTask!
let observation = native.retryStatusObserver!
let watchdog = native.seekWatchdog!
let generations = (native.setupGeneration, native.seekGeneration, native.retryGeneration)
native.dragChanged(DragValue(2, 160))
expect(native.playerOpacity == 1 && native.opacityWrites == 0 && !native.isDismissing,
       "Native pull retains the complete video without fading or changing host state")
expect(native.dismissCalls == 0 && player.pauseCalls == 0,
       "A pull in progress neither pauses nor closes the player")
native.onDismissHook = { native.dismissUsingSystemTransition() }
native.dragEnded(DragValue(2, 160))
expect(native.dismissCalls == 1, "Accepted downward drag invokes native dismissal immediately and rejects reentry")
expect(native.player === player && player.currentItem === item && native.frameAtDismiss == item.frame,
       "The same player and video frame survive through the native dismissal callback")
expect(player.pauseCalls == 1 && native.teardownCalls == 0,
       "Dismissal pauses once without detaching the rendered player")
expect(native.dismissalRequested && !native.isVisible && !native.isPlaying,
       "The committed dismissal closes asynchronous visibility and playback gates")
expect(!native.wasPlayingBeforeBackground && native.userIntentionallyPaused,
       "Foreground playback intent is canceled before the transition")
expect(preparation.canceled && setup.canceled && native.catalogPreparationTask == nil && native.setupTask == nil,
       "Pending media discovery and player setup are canceled and released")
expect(native.setupGeneration != generations.0 && native.seekGeneration != generations.1 && native.retryGeneration != generations.2,
       "Late setup, seek, and retry generations are invalidated")
expect(watchdog.canceled && native.seekWatchdog == nil && item.cancellations == 1, "Dismissal cancels its seek without detaching the retained frame")
expect(observation.invalidated && native.retryStatusObserver == nil && native.retrySeekPosition == nil,
       "Readiness observation and retry seek intent cannot resume closing media")
expect(DispatchQueue.main.callbacks.isEmpty && animationCalls == 0 && native.opacityWrites == 0,
       "Native dismissal has no custom fade, delay, or second transition")
let closedGeneration = native.setupGeneration
native.dragChanged(DragValue(0, 200))
native.dragEnded(DragValue(0, 200))
native.dismissUsingSystemTransition()
expect(native.dismissCalls == 1 && player.pauseCalls == 1 && native.setupGeneration == closedGeneration,
       "Repeated gesture or delayed dismissal requests have no side effects")
native.disappear()
expect(native.sessionObservers.removeAllCalls == 1, "disappearance removes audio-session observers by token")
expect(native.teardownCalls == 1 && native.player == nil && player.currentItem == nil,
       "The production disappearance handler performs teardown after removal")

for value in [DragValue(0, 0), DragValue(0, 99), DragValue(0, 100), DragValue(0, -200),
              DragValue(200, 150), DragValue(-200, 150), DragValue(150, 150)] {
    let rejected = Harness()
    let original = rejected.player!
    rejected.dragChanged(value)
    rejected.dragEnded(value)
    expect(rejected.dismissCalls == 0 && !rejected.dismissalRequested && rejected.player === original,
           "Short, upward, horizontal, and equal-axis drags do not close the Library video")
    expect(rejected.playerOpacity == 1 && rejected.opacityWrites == 0 && original.pauseCalls == 0,
           "Rejected native gestures leave opacity, frame, and playback unchanged")
}
let interrupted = Harness()
interrupted.dragChanged(DragValue(0, 160)) // Recognizer cancellation delivers no onEnded.
expect(interrupted.playerOpacity == 1 && !interrupted.isDismissing && interrupted.dismissCalls == 0,
       "An interrupted native pull leaves no partial fade or displaced state to restore")

let overlay = Harness()
overlay.usesSystemDismissal = false
overlay.dragChanged(DragValue(0, 50))
expect(overlay.playerOpacity == 0.75 && overlay.isDismissing,
       "The existing non-Library overlay keeps its original drag appearance")
overlay.dragEnded(DragValue(0, 50))
expect(overlay.playerOpacity == 1 && !overlay.isDismissing && overlay.dismissCalls == 0,
       "The existing overlay still restores short pulls")
overlay.dragEnded(DragValue(0, 150))
expect(overlay.playerOpacity == 0 && overlay.teardownCalls == 1 && overlay.dismissCalls == 0,
       "The existing overlay continues using its own legacy removal path")
expect(DispatchQueue.main.callbacks.count == 1, "Only the legacy overlay schedules its delayed dismissal")
DispatchQueue.main.drain()
expect(overlay.dismissCalls == 1, "Legacy delayed removal still invokes its host")
print("Video dismissal: \(checks) gesture and lifecycle checks passed")
'''.replace("METHODS", methods)

for path in (source_path, library_path):
    print("SHA256 " + path.name + " " + hashlib.sha256(path.read_bytes()).hexdigest(), flush=True)
with tempfile.TemporaryDirectory(prefix="cue-video-dismissal-") as directory:
    main = Path(directory) / "main.swift"
    binary = Path(directory) / "verify"
    main.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-default-isolation", "MainActor",
                    str(main), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
