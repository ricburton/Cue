#!/usr/bin/env python3
"""Run production catalog-player retry methods against deterministic callback-order fixtures.

Usage: python3 scripts/verify-catalog-player-retry.py [audio|expanded|detail]
No UIKit, playback, network, or app data. This tests retry state transitions;
it does not establish real AVFoundation readiness or lock-screen behavior.
"""
from pathlib import Path
import hashlib
import subprocess
import tempfile
import sys

root = Path(__file__).resolve().parents[1]
mode = sys.argv[1] if len(sys.argv) > 1 else 'audio'
assert mode in ('audio', 'expanded', 'detail')
source_path = root / ('Cue/AudioPlayerView.swift' if mode == 'audio' else 'Cue/VideoPlayerView.swift')
captured_source = source_path.read_text()
source = captured_source
if mode == 'expanded':
    source = source.split('struct VideoPlayerExpandedView: View {', 1)[1].split('struct VideoPlayerDetailView: View {', 1)[0]
elif mode == 'detail':
    source = source.split('struct VideoPlayerDetailView: View {', 1)[1]

def method(name):
    start = source.index('    private func ' + name)
    cursor = source.index('{', start) + 1
    depth = 1
    while depth:
        depth += (source[cursor] == '{') - (source[cursor] == '}')
        cursor += 1
    return source[start:cursor].replace('private func ', 'func ', 1)

names = ['retryCatalogPlayback(', 'seekAfterCatalogRetry(']
if mode != 'audio': names += ['observeCatalogRetryReadiness(', 'failVideoSeek(', 'saveVideoPlaybackState(']
else: names += ['observeSeekReadiness(', 'failSeek(']
names += ['recordPlaybackTime(', 'setPlaybackIntent(', 'seek(to '] if mode == 'audio' else ['setupTimeObserver(', 'togglePlayPause(', 'seekToTime(']
methods = '\n'.join(method(name) for name in names)
if mode != 'audio':
    start = source.index('    private var canSaveVideoPosition:')
    end = source.index('\n    }', start) + len('\n    }')
    methods += '\n' + source[start:end].replace('private var ', 'var ', 1)
    methods = methods.replace('func seekToTime(_ time: Double)', 'func seek(to time: Double)')
fixture = r'''
import Foundation

typealias CMTimeScale = Int32
struct CMTime {
    let seconds: Double
    var isValid: Bool { seconds.isFinite }
    var isIndefinite: Bool { false }
    init(seconds: Double, preferredTimescale: CMTimeScale) { self.seconds = seconds }
    static let zero = CMTime(seconds: 0, preferredTimescale: 600)
}
final class NSKeyValueObservation {
    var active = true
    func invalidate() { active = false }
}
final class Item {
    enum Status { case unknown, readyToPlay, failed }
    enum Option { case initial, new }
    weak var owner: AVPlayer?
    var status = Status.unknown
    let duration = CMTime(seconds: 3600, preferredTimescale: 600)
    private var callbacks: [(NSKeyValueObservation, (Item, Void) -> Void)] = []
    func observe(_ key: KeyPath<Item, Status>, options: [Option], changeHandler: @escaping (Item, Void) -> Void) -> NSKeyValueObservation {
        let token = NSKeyValueObservation()
        callbacks.append((token, changeHandler))
        if options.contains(.initial) { changeHandler(self, ()) }
        return token
    }
    func cancelPendingSeeks() {}
    func currentTime() -> CMTime { owner!.currentTime() }
    func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime, completionHandler: @escaping (Bool) -> Void) { owner!.seek(to: time, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter, completionHandler: completionHandler) }
    func ready() {
        status = .readyToPlay
        for (token, callback) in callbacks where token.active { callback(self, ()) }
    }
}
final class AVPlayer {
    let currentItem: Item? = Item()
    init() { currentItem!.owner = self }
    var seconds = 0.0
    var playCalls = 0
    var isMuted = false
    var volume: Float = 1
    var rate: Float { paused ? 0 : 1 }
    var ticks: [(CMTime) -> Void] = []
    func addPeriodicTimeObserver(forInterval: CMTime, queue: DispatchQueue, using callback: @escaping (CMTime) -> Void) -> Any { ticks.append(callback); return 1 }
    func tick() { for callback in ticks { callback(.zero) } }
    var paused = true
    var seeks: [(Double, (Bool) -> Void)] = []
    func currentTime() -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
    func play() { playCalls += 1; paused = false }
    func pause() { paused = true }
    func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime, completionHandler: @escaping (Bool) -> Void = { _ in }) {
        seeks.append((time.seconds, completionHandler))
    }
    func complete(_ index: Int, finished: Bool = true) {
        let (target, callback) = seeks[index]
        if finished { seconds = target }
        callback(finished)
    }
}
final class VideoPlayerManager {
    static let shared = VideoPlayerManager()
    weak var current: AVPlayer?
    func isCurrentPlayer(_ player: AVPlayer) -> Bool { current === player }
}
final class PlaybackStateManager {
    static let shared = PlaybackStateManager()
    var positions: [Double] = []
    func saveVideoPlayback(assetIdentifier: String, position: Double, isPlaying: Bool) { positions.append(position) }
}
final class Bookmarks { var positions: [Double] = []; func savePlaybackProgress(videoIdentifier: String, timestamp: Double) { positions.append(timestamp) } }
struct Video { let id = "catalog:fixture"; let assetIdentifier: String? = nil }
final class SleepTimerFixture { var interruptions = 0; func interruptFade() { interruptions += 1 } }
enum SleepTimer { static let shared = SleepTimerFixture() }
final class Harness {
    var player: AVPlayer? = AVPlayer()
    var soundCheckVolume: Float = 1
    var isDragging = false
    var isSeeking = false
    var isVisible = true
    var seekGeneration = UUID()
    var duration = 3600.0
    var wasPlayingBeforeBackground = false
    var userIntentionallyPaused = false
    var userPausedFromLockScreen = false
    var isInterrupted = false
    var timeObserver: Any?
    var playerItem: Item? { player?.currentItem }
    let video = Video()
    var assetIdentifier: String { video.id }
    let bookmarkManager = Bookmarks()
    VIDEO_BRIDGES
    var currentTime = 1234.0
    var isPlaying = true
    var retrySeekPosition: Double?
    var retryGeneration = UUID()
    var retryStatusObserver: NSKeyValueObservation?
    var preparationWatchdog: Task<Void, Never>?
    var seekWatchdog: Task<Void, Never>?
    var seekError: String?
    var retryPlayIntent: Bool?
    func saveCurrentPlaybackState() {}
    func savePlaybackProgress() {}
    var remoteInstalls = 0
    var nowPlayingUpdates = 0
    // UIKit/player allocation and teardown are fixture boundaries; the actual
    // recovery, periodic-time gate, intent and seek methods are extracted below.
    func stopPlayer() {
        retryGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        seekError = nil
        retryPlayIntent = nil
        isSeeking = false
        isDragging = false
        player?.currentItem?.cancelPendingSeeks()
        retryStatusObserver?.invalidate()
        retryStatusObserver = nil
        retrySeekPosition = nil
        player?.pause()
        player = nil
    }
    func setupPlayer(automaticallyPlay: Bool = true) {
        player = AVPlayer()
        VIDEO_SETUP
        if automaticallyPlay && retrySeekPosition == nil { player?.play(); isPlaying = true }
    }
    func setupRemoteControls() { remoteInstalls += 1; updateNowPlayingInfo() }
    func updateNowPlayingInfo() { nowPlayingUpdates += 1 }
    func reportVideoPosition(_ position: Double) {}
    METHODS
}
var checks = 0
func expect(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    precondition(value(), message)
}
func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

let h = Harness()
let old = h.player!
h.retryCatalogPlayback()
let replacement = h.player!
expect(replacement !== old && replacement.playCalls == 0, "Retry replaces player without playing from zero")
expect(h.isPlaying && h.retrySeekPosition == 1234, "Retry retains position and active intent")
expect(h.remoteInstalls == 1 && h.nowPlayingUpdates >= 1, "Retry reinstalls remote/Now Playing wiring")
h.recordPlaybackTime(from: old)
h.recordPlaybackTime(from: replacement)
expect(h.currentTime == 1234, "Old-player and replacement-zero callbacks cannot overwrite progress")
replacement.currentItem!.ready(); drain()
expect(replacement.seeks.count == 1 && replacement.seeks[0].0 == 1234, "Readiness seeks to the captured position")
h.recordPlaybackTime(from: replacement)
expect(h.currentTime == 1234, "Pending seek blocks zero progress")
h.setPlaybackIntent(false)
replacement.complete(0); drain()
expect(h.retrySeekPosition == nil && h.currentTime == 1234, "Successful seek releases the progress gate")
expect(!h.isPlaying && replacement.paused && replacement.playCalls == 0, "Pause during recovery wins over old active intent")
h.recordPlaybackTime(from: replacement)
expect(h.currentTime == 1234, "A delayed callback reads the restored live clock")

h.retryCatalogPlayback()
let pausedReplacement = h.player!
expect(!h.isPlaying && pausedReplacement.playCalls == 0, "Already-paused retry stays paused")
h.seek(to: 1800)
pausedReplacement.currentItem!.ready(); drain()
expect(pausedReplacement.seeks.last?.0 == 1800, "Seek before readiness replaces the retry target")
h.setPlaybackIntent(true)
expect(pausedReplacement.playCalls == 0 && h.isPlaying, "Play during recovery records intent without starting at zero")
pausedReplacement.complete(0); drain()
expect(pausedReplacement.playCalls == 1 && h.currentTime == 1800, "Successful seek resumes the latest intent")

h.retryCatalogPlayback()
let seeking = h.player!
seeking.currentItem!.ready(); drain()
h.seek(to: 2206)
expect(seeking.seeks.count == 2, "A newer explicit seek replaces in-flight recovery")
seeking.complete(0); drain()
expect(h.retrySeekPosition == 2206 && seeking.playCalls == 0, "Obsolete completion cannot resume or clear newer seek")
seeking.complete(1); drain()
expect(h.retrySeekPosition == nil && h.currentTime == 2206 && seeking.playCalls == 1, "Latest explicit seek commits exactly")

h.retryCatalogPlayback()
let superseded = h.player!
superseded.currentItem!.ready(); drain()
h.retryCatalogPlayback()
let newest = h.player!
superseded.complete(0); drain()
expect(h.player === newest && h.retrySeekPosition == 2206 && newest.playCalls == 0, "Old-player completion cannot release a replacement's gate")
newest.currentItem!.ready(); drain()
newest.complete(0, finished: false); drain()
expect(h.retrySeekPosition == 2206 && newest.playCalls == 0, "Failed seek cannot autoplay or expose zero progress")
h.recordPlaybackTime(from: newest)
expect(h.currentTime == 2206, "Failed seek retains persisted position")
h.seek(to: 2300)
h.stopPlayer()
newest.complete(1); drain()
expect(h.player == nil && newest.playCalls == 0, "Completion after dismissal cannot restart playback")
expect(h.remoteInstalls == 5, "Every replacement reinstalls controls")
print("MODE catalog retry: \(checks) callback-order checks passed")
'''.replace('METHODS', methods).replace('MODE', mode)
bridges = ''
setup = ''
if mode != 'audio':
    bridges = '''
    init() { VideoPlayerManager.shared.current = player; setupTimeObserver() }
    func stopPlayerImmediately() { stopPlayer() }
    func recordPlaybackTime(from observed: AVPlayer) { observed.tick() }
    func setPlaybackIntent(_ intent: Bool) { if isPlaying != intent { togglePlayPause() } }
    '''
    setup = 'VideoPlayerManager.shared.current = player; setupTimeObserver(); setupRemoteControls()'
fixture = fixture.replace('VIDEO_BRIDGES', bridges).replace('VIDEO_SETUP', setup)
if mode != 'audio':
    extra = r'''
let failedActive = Harness()
failedActive.isPlaying = false
failedActive.wasPlayingBeforeBackground = true
failedActive.retryCatalogPlayback()
expect(failedActive.isPlaying && failedActive.player!.playCalls == 0, "Failure-induced zero rate retains active intent but cannot start from zero")
let deliberatelyPaused = Harness()
deliberatelyPaused.isPlaying = false
deliberatelyPaused.wasPlayingBeforeBackground = true
deliberatelyPaused.userIntentionallyPaused = true
deliberatelyPaused.retryCatalogPlayback()
expect(!deliberatelyPaused.isPlaying && deliberatelyPaused.player!.playCalls == 0, "Explicit pause overrides retained background-playing state")
'''
    fixture = fixture.replace('print("' + mode + ' catalog retry:', extra + '\nprint("' + mode + ' catalog retry:')
if mode == 'expanded':
    fixture = fixture.replace('print("expanded catalog retry:', '''
expect(!PlaybackStateManager.shared.positions.contains(0), "Periodic state persistence never receives replacement zero")
print("expanded catalog retry:''')
print('SHA256 ' + source_path.name + ' ' + hashlib.sha256(captured_source.encode()).hexdigest(), flush=True)
with tempfile.TemporaryDirectory(prefix='cue-audio-retry-') as directory:
    main = Path(directory) / 'main.swift'
    binary = Path(directory) / 'verify'
    main.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-default-isolation', 'MainActor', str(main), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
