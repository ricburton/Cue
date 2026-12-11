import AVFoundation
import Combine
import MediaPlayer

@MainActor
final class LibraryPlayer: ObservableObject {
    static let shared = LibraryPlayer()
    let player = AVPlayer()
    @Published private(set) var mix: Mix?
    @Published private(set) var playing = false
    @Published private(set) var loading = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var problem: String?
    @Published private(set) var waitingForMedia = false
    @Published private(set) var sleepDeadline: Date?
    @Published private(set) var stopAfterMix = false
    @Published private(set) var speed: Float = 1
    private var timer: Task<Void, Never>?
    private var queue: [Mix] = []
    private var index = 0
    private var openTask: Task<Void, Never>?
    private enum Source { case saved, stream, videoFile }
    private var alternatives: [Source] = []
    private var attempt = UUID()
    private var preparing = false
    private var wantsPlayback = false
    private var waitNotice: Task<Void, Never>?
    private var commands: [(MPRemoteCommand, Any)] = []
    private var subscriptions = Set<AnyCancellable>()
    private var itemStatus: NSKeyValueObservation?
    private var timeToken: Any?
    private var lastCheckpoint = 0
    private var resumeAfterInterruption = false

    private init() {
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] status in
            guard let self else { return }
            guard self.player.timeControlStatus == status else { return }
            self.playing = self.wantsPlayback && status == .playing
            if self.player.currentItem != nil && !self.preparing {
                self.loading = self.wantsPlayback && status == .waitingToPlayAtSpecifiedRate
            }
            self.updateWaitingNotice()
            self.publishNowPlaying()
        }.store(in: &subscriptions)
        let center = NotificationCenter.default
        center.publisher(for: .cuePlaybackFocusChanged).sink { [weak self] note in
            guard let self, note.object as? String != CuePlaybackFocus.Source.library.rawValue else { return }
            self.openTask?.cancel()
            self.loading = false
            self.resumeAfterInterruption = false
            self.pause()
            self.cancelSleep()
            self.detachCommands()
        }.store(in: &subscriptions)
        center.publisher(for: .AVPlayerItemDidPlayToEndTime).receive(on: DispatchQueue.main).sink { [weak self] note in
            guard let self, self.ownsFocus, let ended = note.object as? AVPlayerItem, ended === self.player.currentItem else { return }
            if let mix = self.mix { UserDefaults.standard.removeObject(forKey: self.progressKey(mix)) }
            self.elapsed = 0
            if self.stopAfterMix {
                self.cancelSleep()
                self.seek(0)
                self.pause()
            } else if self.hasNext { self.step(1) }
            else { self.seek(0); self.pause() }
        }.store(in: &subscriptions)
        center.publisher(for: UIApplication.didEnterBackgroundNotification).sink { [weak self] _ in
            self?.checkpoint()
        }.store(in: &subscriptions)
        center.publisher(for: .AVPlayerItemFailedToPlayToEndTime).receive(on: DispatchQueue.main).sink { [weak self] note in
            guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self.handleFailure(error ?? URLError(.cannotDecodeContentData), attempt: self.attempt)
        }.store(in: &subscriptions)
        center.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main).sink { [weak self] note in
            guard let self, self.ownsFocus, let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
            if type == AVAudioSession.InterruptionType.began.rawValue {
                self.resumeAfterInterruption = self.wantsPlayback
                self.pause()
            } else {
                let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if self.resumeAfterInterruption && options.contains(.shouldResume) { self.resume() }
                self.resumeAfterInterruption = false
            }
        }.store(in: &subscriptions)
        center.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main).sink { [weak self] note in
            if self?.ownsFocus == true, note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.pause() }
        }.store(in: &subscriptions)
        timeToken = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.preparing, self.problem == nil,
                      self.player.currentItem?.status == .readyToPlay else { return }
                let seconds = self.player.currentTime().seconds
                guard seconds.isFinite, seconds >= 0 else { return }
                if self.playing && seconds > 0, let current = self.mix {
                    LibraryCollection.shared.record(current)
                }
                self.elapsed = seconds
                if let length = self.player.currentItem?.duration.seconds, length.isFinite { self.duration = length }
                if self.playing && abs(Int(seconds) - self.lastCheckpoint) >= 5 { self.checkpoint() }
                self.publishNowPlaying()
            }
        }
    }

    var hasPrevious: Bool { index > 0 }
    var hasNext: Bool { index + 1 < queue.count }
    private var ownsFocus: Bool { CuePlaybackFocus.current == .library }
    private func progressKey(_ mix: Mix) -> String { "CueLibraryPosition." + mix.id }
    private func checkpoint() {
        guard let mix, elapsed.isFinite, elapsed >= 0 else { return }
        UserDefaults.standard.set(elapsed, forKey: progressKey(mix))
        lastCheckpoint = Int(elapsed)
    }
    func restore(from list: [Mix]) {
        guard mix == nil, CuePlaybackFocus.current == nil,
              UserDefaults.standard.string(forKey: "CueLastPlaybackSource") == CuePlaybackFocus.Source.library.rawValue,
              let id = UserDefaults.standard.string(forKey: "CueLastLibraryMix"),
              let restored = list.firstIndex(where: { $0.id == id }) else { return }
        queue = list
        index = restored
        mix = list[restored]
        elapsed = UserDefaults.standard.double(forKey: progressKey(list[restored]))
        duration = list[restored].duration ?? 0
    }
    func open(_ selection: Mix, in list: [Mix]) {
        checkpoint()
        let selectionIndex = list.firstIndex { $0.id == selection.id }
        queue = selectionIndex == nil ? [selection] : list
        index = selectionIndex ?? 0
        mix = selection
        elapsed = UserDefaults.standard.double(forKey: progressKey(selection))
        lastCheckpoint = Int(elapsed)
        duration = selection.duration ?? 0
        problem = nil
        claim()
        UserDefaults.standard.set(selection.id, forKey: "CueLastLibraryMix")
        let downloads = LibraryDownloads.shared
        alternatives = []
        if FileManager.default.fileExists(atPath: downloads.local(selection).path) { alternatives.append(.saved) }
        alternatives.append(.stream)
        if selection.isTranscoded, selection.streamHLSURL != nil, selection.streamHLSURL != selection.url {
            alternatives.append(.videoFile)
        }
        startNextSource(for: selection)
    }

    private func startNextSource(for selection: Mix) {
        guard !alternatives.isEmpty else { return }
        let source = alternatives.removeFirst()
        let token = UUID()
        attempt = token
        openTask?.cancel()
        itemStatus = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        wantsPlayback = true
        loading = true
        playing = false
        preparing = true
        waitNotice?.cancel()
        waitNotice = nil
        waitingForMedia = false
        updateWaitingNotice()
        let start = elapsed
        openTask = Task {
            do {
                let url: URL
                switch source {
                case .saved: url = LibraryDownloads.shared.local(selection)
                case .stream: url = try await LibraryDownloads.shared.playbackURL(for: selection, preferSaved: false)
                case .videoFile: url = selection.url
                }
                try Task.checkCancellation()
                let item = AVPlayerItem(url: url)
                player.replaceCurrentItem(with: item)
                observeFailure(of: item, attempt: token)
                if start > 0 && (duration == 0 || start < duration - 2) {
                    await player.seek(to: CMTime(seconds: start, preferredTimescale: 600))
                }
                try Task.checkCancellation()
                guard token == attempt, player.currentItem === item else { return }
                preparing = false
                player.playImmediately(atRate: speed)
            } catch {
                if !Task.isCancelled { handleFailure(error, attempt: token) }
            }
        }
    }

    private func updateWaitingNotice() {
        guard wantsPlayback, loading else {
            waitNotice?.cancel()
            waitNotice = nil
            waitingForMedia = false
            return
        }
        guard waitNotice == nil else { return }
        waitNotice = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.wantsPlayback, self.loading else { return }
            self.waitingForMedia = true
        }
    }

    private func handleFailure(_ error: Error, attempt token: UUID) {
        guard token == attempt, wantsPlayback, ownsFocus, let mix else { return }
        if !alternatives.isEmpty {
            startNextSource(for: mix)
            return
        }
        pause()
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain, failure.code == URLError.notConnectedToInternet.rawValue {
            problem = "This mix needs a connection. Reconnect and retry, or choose a downloaded mix."
        } else if failure.domain == NSURLErrorDomain, failure.code == URLError.userAuthenticationRequired.rawValue {
            problem = "Refresh Music and retry this mix."
        } else {
            problem = "Cue couldn’t play this mix. " + failure.localizedDescription
        }
    }

    private func observeFailure(of item: AVPlayerItem, attempt token: UUID) {
        itemStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item, item.status == .failed else { return }
                self.handleFailure(item.error ?? URLError(.cannotDecodeContentData), attempt: token)
            }
        }
    }
    func setSpeed(_ value: Float) {
        speed = value
        if player.rate != 0 { player.rate = value }
    }

    func sleep(inMinutes minutes: Int?) {
        cancelSleep()
        guard let minutes else { stopAfterMix = true; return }
        let seconds = minutes * 60
        sleepDeadline = Date().addingTimeInterval(Double(seconds))
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.pause()
            self?.cancelSleep()
        }
    }

    func cancelSleep() {
        timer?.cancel()
        timer = nil
        sleepDeadline = nil
        stopAfterMix = false
    }

    func unloadLocalCopy() {
        guard (player.currentItem?.asset as? AVURLAsset)?.url.isFileURL == true else { return }
        pause()
        itemStatus = nil
        player.replaceCurrentItem(with: nil)
    }

    func updateQueue(_ list: [Mix]) {
        guard let mix, let current = list.firstIndex(where: { $0.id == mix.id }) else { return }
        queue = list
        index = current
        if ownsFocus {
            MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = hasNext
            MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = hasPrevious
        }
    }

    func step(_ offset: Int) {
        let target = index + offset
        guard queue.indices.contains(target) else { return }
        open(queue[target], in: queue)
    }
    func pause() {
        wantsPlayback = false
        openTask?.cancel()
        preparing = false
        player.pause()
        loading = false
        playing = false
        updateWaitingNotice()
        checkpoint()
    }
    func retry() {
        if let mix { open(mix, in: queue) }
    }
    func resume() {
        guard let mix else { return }
        if player.currentItem == nil || player.currentItem?.status == .failed || problem != nil {
            open(mix, in: queue)
        } else {
            claim()
            wantsPlayback = true
            player.playImmediately(atRate: speed)
        }
    }
    func toggle() { if playing || loading { pause() } else { resume() } }
    func seek(_ seconds: Double) {
        guard seconds.isFinite, duration > 0 else { return }
        elapsed = min(max(seconds, 0), duration)
        player.seek(to: CMTime(seconds: elapsed, preferredTimescale: 600))
        checkpoint()
    }
    private func claim() {
        CuePlaybackFocus.claim(.library)
        try? AVAudioSession.sharedInstance().setActive(true)
        if commands.isEmpty {
            let center = MPRemoteCommandCenter.shared()
            bind(center.playCommand) { self.resume() }
            bind(center.pauseCommand) { self.pause() }
            bind(center.togglePlayPauseCommand) { self.toggle() }
            bind(center.nextTrackCommand) { self.step(1) }
            bind(center.previousTrackCommand) { self.step(-1) }
            let change = center.changePlaybackPositionCommand
            change.isEnabled = true
            commands.append((change, change.addTarget { [weak self] event in
                guard let value = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
                Task { @MainActor in if self?.ownsFocus == true { self?.seek(value) } }
                return .success
            }))
        }
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = hasNext
        MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = hasPrevious
    }
    private func bind(_ command: MPRemoteCommand, action: @escaping @MainActor () -> Void) {
        command.isEnabled = true
        commands.append((command, command.addTarget { [weak self] _ in
            Task { @MainActor in if self?.ownsFocus == true { action() } }
            return .success
        }))
    }
    private func detachCommands() {
        for (command, target) in commands { command.removeTarget(target) }
        commands.removeAll()
    }
    private func publishNowPlaying() {
        guard ownsFocus, let mix else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: mix.title, MPMediaItemPropertyArtist: mix.artist ?? "Cue",
            MPMediaItemPropertyPlaybackDuration: duration, MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: player.rate
        ]
    }
}

extension Mix {
    var originalPlaybackSource: (name: String, url: URL)? {
        guard let sourceURL, sourceURL.scheme?.lowercased() == "https",
              sourceURL.user == nil, sourceURL.password == nil, sourceURL.port == nil else { return nil }
        if let id = YouTubeLink.videoID(from: sourceURL.absoluteString),
           let canonical = URL(string: "https://www.youtube.com/watch?v=" + id) {
            return ("YouTube", canonical)
        }
        guard let host = sourceURL.host?.lowercased(), ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"].contains(host),
              var canonical = URLComponents(url: sourceURL, resolvingAgainstBaseURL: false) else { return nil }
        let parts = canonical.path.split(separator: "/")
        guard parts.count == 2, parts.allSatisfy({ $0.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil }) else { return nil }
        canonical.host = "soundcloud.com"
        canonical.query = nil
        canonical.fragment = nil
        return canonical.url.map { ("SoundCloud", $0) }
    }
}
