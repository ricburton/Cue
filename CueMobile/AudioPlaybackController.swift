import AVFoundation
import Combine
import MediaPlayer
import UIKit

enum AudioRepeatMode: String, CaseIterable {
    case off = "Off"
    case one = "One track"
    case all = "All tracks"
}

@MainActor
final class AudioPlaybackController: ObservableObject {
    static let shared = AudioPlaybackController()

    @Published private(set) var currentFile: AudioFile?
    @Published private(set) var queue: [AudioFile] = []
    @Published private(set) var position: Double = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isWaiting = false
    @Published var errorMessage: String?

    @Published private(set) var shuffleEnabled = UserDefaults.standard.bool(forKey: "audioShuffle")
    @Published private(set) var repeatMode = AudioRepeatMode(rawValue: UserDefaults.standard.string(forKey: "audioRepeat") ?? "") ?? .off

    private var orderedQueue: [AudioFile] = []

    private struct QueueSnapshot: Codable {
        let current: String
        let playedOrder: [String]
        let originalOrder: [String]
    }
    private let queueKey = "audioPlayQueue"
    private let player = AVPlayer()
    private var timeObserver: Any?
    private var playbackEndObserver: NSObjectProtocol?
    private var itemStatus: NSKeyValueObservation?
    private var controlStatus: NSKeyValueObservation?
    private var accessedFileURL: URL?
    private var notifications = Set<AnyCancellable>()
    private var targets: [(MPRemoteCommand, Any)] = []
    private var ownsFocus = false
    private var resumeAfterInterruption = false
    private var lastCheckpoint: Double = 0
    private var reachedEnd = false
    private var pendingSeek: UUID?
    private var mediaArtwork: MPMediaItemArtwork?

    var index: Int? { queue.firstIndex { $0.id == currentFile?.id } }
    var hasPrevious: Bool { index.map { $0 > 0 || repeatMode == .all } ?? false }
    var hasNext: Bool { index.map { $0 + 1 < queue.count || repeatMode == .all } ?? false }
    var upcoming: [AudioFile] { index.map { Array(queue.dropFirst($0 + 1)) } ?? [] }

    private init() {
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        let center = NotificationCenter.default
        center.publisher(for: .cuePlaybackFocusChanged).sink { [weak self] note in
            guard let self, let source = note.object as? String, source != CuePlaybackFocus.Source.audio.rawValue, self.ownsFocus else { return }
            self.ownsFocus = false
            self.pause()
            self.removeRemoteControls()
        }.store(in: &notifications)

        center.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in
            if self?.ownsFocus == true { self?.checkpoint() }
        }.store(in: &notifications)

        center.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main).sink { [weak self] note in
            guard let self, self.ownsFocus, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let interruption = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch interruption {
            case .began:
                let playing = self.isPlaying
                self.pause()
                self.resumeAfterInterruption = playing
            case .ended:
                let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if self.resumeAfterInterruption && options.contains(.shouldResume) { self.resume() }
                self.resumeAfterInterruption = false
            @unknown default: break
            }
        }.store(in: &notifications)

        center.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main).sink { [weak self] note in
            if self?.ownsFocus == true, let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                self?.pause()
            }
        }.store(in: &notifications)
    }

    func open(_ file: AudioFile, queue: [AudioFile], position requestedPosition: Double? = nil) {
        orderedQueue = queue.contains(file) ? queue : [file]
        self.queue = shuffleEnabled ? [file] + orderedQueue.filter { $0 != file }.shuffled() : orderedQueue
        select(file, position: requestedPosition)
    }

    func restore(_ file: AudioFile, library: [AudioFile], position: Double) {
        guard let data = UserDefaults.standard.data(forKey: queueKey),
              let saved = try? JSONDecoder().decode(QueueSnapshot.self, from: data), saved.current == file.id else {
            open(file, queue: library, position: position)
            return
        }
        let files = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let restored = saved.playedOrder.compactMap { files[$0] }
        let ordered = saved.originalOrder.compactMap { files[$0] }
        guard restored.contains(file), Set(restored.map(\.id)) == Set(ordered.map(\.id)) else {
            open(file, queue: library, position: position)
            return
        }
        queue = restored
        orderedQueue = ordered
        select(file, position: position)
    }

    func select(_ file: AudioFile, position requestedPosition: Double? = nil, autoplay: Bool = true) {
        guard queue.contains(file) else { return }
        if currentFile != nil { checkpoint() }
        tearDownItem()
        currentFile = file
        persistQueue()
        position = 0
        lastCheckpoint = 0
        reachedEnd = false
        errorMessage = nil
        isPlaying = false
        isWaiting = false
        mediaArtwork = file.artwork.map { image in MPMediaItemArtwork(boundsSize: image.size) { _ in image } }

        guard let url = file.fileURL else {
            fail("Cue couldn’t locate “\(file.title)”. Import the file again from Files.")
            return
        }
        if url.startAccessingSecurityScopedResource() { accessedFileURL = url }
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        itemStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            let status = observed.status
            let message = observed.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === observed, status == .failed else { return }
                self.fail(message ?? "Cue couldn’t play this file. Import it again from Files.")
            }
        }
        controlStatus = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                self.isWaiting = self.isPlaying && self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.player.currentItem === item, self.pendingSeek == nil, !self.reachedEnd, time.seconds.isFinite else { return }
                self.position = max(0, min(time.seconds, file.duration))
                if self.isPlaying && abs(self.position - self.lastCheckpoint) >= 10 { self.checkpoint() }
            }
        }
        playbackEndObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.player.currentItem === item, self.isPlaying else { return }
                self.reachedEnd = true
                self.position = file.duration
                self.isPlaying = false
                self.checkpoint()
                if self.repeatMode == .one { self.resume() }
                else if self.hasNext { self.next() }
                else { self.updateNowPlaying() }
            }
        }

        let saved = requestedPosition ?? BookmarkManager.shared.getPlaybackProgress(videoIdentifier: "audio_\(file.id)")
        let resumeLimit = requestedPosition == nil ? file.duration - 1 : file.duration
        if saved.isFinite, saved > 0, saved < resumeLimit { seek(to: saved) }
        if autoplay { resume() } else { updateNowPlaying() }
    }

    func resume() {
        guard let currentFile else { return }
        if player.currentItem == nil || player.currentItem?.status == .failed {
            select(currentFile)
            return
        }
        if !ownsFocus {
            CuePlaybackFocus.claim(.audio)
            ownsFocus = true
            installRemoteControls()
        }
        do { try AVAudioSession.sharedInstance().setActive(true) }
        catch { fail(error.localizedDescription); return }
        if reachedEnd { seek(to: 0) }
        isPlaying = true
        player.play()
        updateNowPlaying()
        checkpoint()
    }

    func pause() {
        resumeAfterInterruption = false
        player.pause()
        isPlaying = false
        isWaiting = false
        checkpoint()
        updateNowPlaying()
    }

    func toggle() { isPlaying ? pause() : resume() }

    func seek(to value: Double) {
        guard let file = currentFile, player.currentItem != nil, value.isFinite else { return }
        reachedEnd = false
        position = min(max(0, value), file.duration)
        let token = UUID()
        pendingSeek = token
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard self?.pendingSeek == token else { return }
                self?.pendingSeek = nil
            }
        }
        checkpoint()
        updateNowPlaying()
    }

    func previous() {
        guard let index, hasPrevious else { return }
        select(queue[index == 0 ? queue.count - 1 : index - 1])
    }

    func next() {
        guard let index, hasNext else { return }
        if index + 1 < queue.count {
            select(queue[index + 1])
        } else {
            if shuffleEnabled && queue.count > 1 {
                let last = queue[index]
                queue.shuffle()
                if queue.first == last { queue.swapAt(0, 1) }
            }
            select(queue[0], position: 0)
        }
    }

    func setRepeat(_ mode: AudioRepeatMode) {
        repeatMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "audioRepeat")
        updateNowPlaying()
    }

    func setShuffle(_ enabled: Bool) {
        guard enabled != shuffleEnabled else { return }
        shuffleEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "audioShuffle")
        guard let index else { return }
        let history = queue.prefix(index + 1)
        let played = Set(history.map(\.id))
        queue = Array(history) + (enabled ? upcoming.shuffled() : orderedQueue.filter { !played.contains($0.id) })
        queueDidChange()
    }

    func replaceUpcoming(_ files: [AudioFile], replacing displayed: [AudioFile]) {
        // A song may finish while a drag or swipe is in progress.
        guard let index, upcoming == displayed else { return }
        let kept = Set(files.map(\.id))
        guard kept.count == files.count, kept.isSubset(of: Set(displayed.map(\.id))) else { return }
        let removed = Set(displayed.map(\.id)).subtracting(kept)
        queue = Array(queue.prefix(index + 1)) + files
        if shuffleEnabled { orderedQueue.removeAll { removed.contains($0.id) } }
        else { orderedQueue = queue }
        queueDidChange()
    }

    func enqueue(_ file: AudioFile, playNext: Bool) {
        guard let currentFile else { open(file, queue: [file]); return }
        guard currentFile != file else { return }
        func inserting(in list: [AudioFile]) -> [AudioFile] {
            var result = list.filter { $0 != file }
            let insertion = playNext ? result.firstIndex(of: currentFile).map { $0 + 1 } : nil
            result.insert(file, at: insertion ?? result.count)
            return result
        }
        queue = inserting(in: queue)
        orderedQueue = inserting(in: orderedQueue)
        queueDidChange()
    }

    func refreshImportedFile(_ file: AudioFile) {
        guard let index = queue.firstIndex(of: file) else { return }
        queue[index] = file
        if let index = orderedQueue.firstIndex(of: file) { orderedQueue[index] = file }
        if currentFile == file { currentFile = file }
    }

    func removeFromQueue(_ file: AudioFile) {
        guard let removed = queue.firstIndex(of: file) else { return }
        let wasPlaying = isPlaying
        queue.remove(at: removed)
        orderedQueue.removeAll { $0 == file }
        if file == currentFile {
            if queue.isEmpty { stop(); return }
            let target = removed < queue.count ? removed : (repeatMode == .all ? 0 : queue.count - 1)
            select(queue[target], autoplay: wasPlaying && (removed < queue.count || repeatMode == .all))
        }
        queueDidChange()
    }

    private func persistQueue() {
        guard let currentFile else { return }
        let saved = QueueSnapshot(current: currentFile.id, playedOrder: queue.map(\.id), originalOrder: orderedQueue.map(\.id))
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: queueKey) }
    }

    private func queueDidChange() {
        persistQueue()
        updateNowPlaying()
    }

    func stop() {
        pause()
        tearDownItem()
        removeRemoteControls()
        if ownsFocus { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
        ownsFocus = false
        currentFile = nil
        queue = []
        orderedQueue = []
        UserDefaults.standard.removeObject(forKey: queueKey)
        position = 0
        mediaArtwork = nil
    }

    private func fail(_ message: String) {
        pause()
        errorMessage = message
    }

    private func tearDownItem() {
        player.pause()
        itemStatus = nil
        controlStatus = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let playbackEndObserver { NotificationCenter.default.removeObserver(playbackEndObserver) }
        playbackEndObserver = nil
        player.replaceCurrentItem(with: nil)
        accessedFileURL?.stopAccessingSecurityScopedResource()
        accessedFileURL = nil
        pendingSeek = nil
    }

    private func checkpoint() {
        guard let file = currentFile else { return }
        lastCheckpoint = position
        let savedPosition = reachedEnd ? 0 : position
        BookmarkManager.shared.savePlaybackProgress(videoIdentifier: "audio_\(file.id)", timestamp: savedPosition)
        if ownsFocus {
            PlaybackStateManager.shared.saveAudioFilePlayback(file: file, position: savedPosition, isPlaying: isPlaying)
            PlaybackStateManager.shared.saveImmediately()
        }
    }

    private func installRemoteControls() {
        removeRemoteControls()
        let commands = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, _ action: @escaping @MainActor () -> Void) {
            command.isEnabled = true
            let target = command.addTarget { [weak self] _ in
                Task { @MainActor [weak self] in if self?.ownsFocus == true { action() } }
                return .success
            }
            targets.append((command, target))
        }
        bind(commands.playCommand, resume)
        bind(commands.pauseCommand, pause)
        bind(commands.togglePlayPauseCommand, toggle)
        bind(commands.nextTrackCommand, next)
        bind(commands.previousTrackCommand, previous)
        for (command, sign) in [(commands.skipBackwardCommand, -1.0), (commands.skipForwardCommand, 1.0)] {
            command.isEnabled = true
            command.preferredIntervals = [30]
            let target = command.addTarget { [weak self] event in
                let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 30
                Task { @MainActor [weak self] in if let self, self.ownsFocus { self.seek(to: self.position + sign * interval) } }
                return .success
            }
            targets.append((command, target))
        }
        commands.changePlaybackPositionCommand.isEnabled = true
        let target = commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = event.positionTime
            Task { @MainActor [weak self] in if self?.ownsFocus == true { self?.seek(to: time) } }
            return .success
        }
        targets.append((commands.changePlaybackPositionCommand, target))
    }

    private func removeRemoteControls() {
        for (command, target) in targets { command.removeTarget(target) }
        targets.removeAll()
    }

    private func updateNowPlaying() {
        guard ownsFocus, let file = currentFile else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: file.title, MPMediaItemPropertyPlaybackDuration: file.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position, MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count
        ]
        info[MPMediaItemPropertyArtist] = file.artist
        info[MPMediaItemPropertyArtwork] = mediaArtwork
        info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = hasNext
        MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = hasPrevious
    }
}
