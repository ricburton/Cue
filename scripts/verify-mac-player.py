#!/usr/bin/env python3
"""Exercise production Mac transport methods with controlled seek completion order.

No app data or live media is changed. Native playback is checked in Cue separately.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'CueMac/MacPlayer.swift').read_text()
def method(name):
    import re
    match = re.search(r'    (?:private )?func ' + name + r'\(', source)
    assert match, name
    start = match.start()
    cursor = source.index('{', start) + 1
    depth = 1
    while depth:
        depth += (source[cursor] == '{') - (source[cursor] == '}')
        cursor += 1
    return source[start:cursor].replace('private func', 'func')

methods = '\n'.join(method(name) for name in (
    'togglePlay', 'play', 'pause', 'setPlaybackIntent', 'seek', 'resetSeeking', 'chaseSeek', 'skip'))
prefix = r'''
import Foundation
import AVFoundation
struct TestLog { func debug(_ message: String) {} }
let playerLog = TestLog()
func formatClock(_ value: Double) -> String { String(value) }
@MainActor final class TestNowPlaying { func update() {} }
@MainActor final class MomentsSyncClient {
    static let shared = MomentsSyncClient()
    func requestSync(immediate: Bool) {}
}
@MainActor final class AVPlayerItem {
    enum Status { case readyToPlay, failed }
    var status = Status.readyToPlay
    var seconds = 600.0
    var pending: [(CMTime, CheckedContinuation<Bool, Never>)] = []
    func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) async -> Bool {
        await withCheckedContinuation { pending.append((time, $0)) }
    }
    func finish(_ success: Bool = true) {
        let (time, continuation) = pending.removeFirst()
        if success { seconds = time.seconds }
        continuation.resume(returning: success)
    }
    func cancelPendingSeeks() { while !pending.isEmpty { finish(false) } }
    func currentTime() -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
}
@MainActor final class AVPlayer {
    var currentItem: AVPlayerItem? = AVPlayerItem()
    var rate: Float = 0
    var playCalls = 0
    func pause() { rate = 0 }
    func play() { rate = 1; playCalls += 1 }
}
@MainActor final class Harness {
    let player = AVPlayer()
    let nowPlaying = TestNowPlaying()
    var mix: String? = "fixture"
    var duration = 10000.0
    var currentTime = 600.0
    var isPlaying = false
    var isLoading = false
    var errorMessage: String?
    var playbackActivity: NSObjectProtocol?
    var seekTarget: (time: CMTime, precise: Bool)?
    var isSeeking = false
    var seekGeneration = 0
    var openGeneration = 0
    var seekTask: Task<Void, Never>?
    var seekItem: AVPlayerItem?
    func cancelUpNext() {}
    func interruptSleepFade() {}
    func saveProgress() {}
'''
suffix = r'''
}
@main struct Tests {
    @MainActor static func settle() async { try? await Task.sleep(for: .milliseconds(30)) }
    @MainActor static func main() async {
        let p = Harness()
        p.play()
        precondition(p.isPlaying && p.player.rate == 1)
        p.skip(by: 360)
        await settle()
        precondition(p.isPlaying && p.player.rate == 0 && p.isSeeking)
        precondition(p.currentTime == 960)
        // A pause while the decoder seeks must survive the completion callback.
        p.togglePlay()
        p.player.currentItem!.finish()
        await settle()
        precondition(!p.isPlaying && p.player.rate == 0 && !p.isSeeking)
        p.skip(by: -360)
        await settle()
        precondition(p.currentTime == 600)
        p.play()
        precondition(p.player.rate == 0) // play waits for the seek
        p.player.currentItem!.finish()
        await settle()
        precondition(p.isPlaying && p.player.rate == 1)
        // Repeated skips accumulate, and only the newest target resumes playback.
        p.skip(by: 360)
        await settle()
        p.skip(by: 360)
        p.skip(by: -360)
        precondition(p.currentTime == 960)
        p.player.currentItem!.finish()
        await settle()
        precondition(p.isSeeking && p.player.rate == 0)
        p.player.currentItem!.finish()
        await settle()
        precondition(!p.isSeeking && p.currentTime == 960 && p.player.rate == 1)
        // A replaced item's callback cannot seek or start the replacement.
        p.skip(by: 360)
        await settle()
        p.resetSeeking()
        p.openGeneration += 1
        p.pause()
        p.player.currentItem = AVPlayerItem()
        await settle()
        precondition(!p.isSeeking && !p.isPlaying && p.player.rate == 0)
        p.skip(by: -.infinity)
        precondition(!p.isSeeking)
        p.skip(by: -100000)
        await settle()
        precondition(p.currentTime == 0)
        p.player.currentItem!.finish()
        await settle()
        p.skip(by: 100000)
        await settle()
        precondition(p.currentTime == p.duration)
        p.player.currentItem!.finish()
        await settle()
        p.play()
        await settle()
        precondition(p.currentTime == 0 && p.isSeeking)
        p.player.currentItem!.finish()
        await settle()
        precondition(p.isPlaying && p.player.rate == 1)
        p.pause()
        precondition(p.playbackActivity == nil)
        p.isLoading = true
        p.play()
        precondition(!p.isPlaying)
        p.isLoading = false
        p.player.currentItem!.status = .failed
        p.play()
        precondition(!p.isPlaying)
        print("PASS: six-minute skips, pause/play during seeking, rapid skips, stale callbacks, bounds, end replay, loading guard, activity cleanup")
    }
}
'''
with tempfile.TemporaryDirectory(prefix='cue-mac-player-') as work:
    work = Path(work)
    (work / 'Tests.swift').write_text(prefix + methods + suffix)
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '5',
                    str(root / 'CueMac/MacPlaybackDeadline.swift'), str(work / 'Tests.swift'),
                    '-o', str(work / 'tests')], check=True)
    subprocess.run([str(work / 'tests')], check=True, timeout=30)
