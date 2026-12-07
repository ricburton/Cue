//
//  NowPlayingSession.swift
//  Cue
//
//  Keeps an audio mix playing after its full-screen player closes, the way Apple Music and
//  SoundCloud do. AudioPlayerView hands its live AVPlayer here when it disappears while
//  playing and takes it back (same player, no gap) when that mix is opened again. While the
//  session owns playback it drives the lock screen, saves progress, advances to the next
//  mix and backs the mini player above the tab bar.
//

import AVFoundation
import Combine
import MediaPlayer
import OSLog
import UIKit

private let sessionLog = Logger(subsystem: "Cue", category: "NowPlaying")

@MainActor
final class NowPlayingSession: ObservableObject {
    static let shared = NowPlayingSession()

    /// The mix playing in the background (nil when nothing is).
    @Published private(set) var file: AudioFile?
    @Published private(set) var isPlaying = false
    /// Published once a second: enough for the mini player's progress line.
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    /// Set by the mini player; the root view presents the full player for `file`.
    @Published var isExpanded = false
    /// True while the root presents a full player (opened from the mini player). The Library
    /// can't present over it, so it leaves playback requests for the root to reroute.
    var rootPlayerPresented = false

    private(set) var allFiles: [AudioFile] = []
    /// The full player currently on screen. Only it may hand off on close: when a player is
    /// replaced (next mix) the new one can appear before the old one disappears.
    private(set) var foregroundPlayerID: UUID?

    func claimForeground(_ id: UUID) { foregroundPlayerID = id }
    func isForeground(_ id: UUID) -> Bool { foregroundPlayerID == id }
    func releaseForeground(_ id: UUID) { if foregroundPlayerID == id { foregroundPlayerID = nil } }
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var rateObserver: NSKeyValueObservation?
    private var itemStatusObserver: NSKeyValueObservation?
    private var accessedURL: URL?
    private var lastSavedTime: TimeInterval = 0
    @Published private(set) var playbackError: String?
    private var pendingSeekPosition: Double?
    private var retryPlayIntent: Bool?
    private var seekGeneration = UUID()
    private var seekStatusObserver: NSKeyValueObservation?
    private var seekWatchdog: Task<Void, Never>?

    private var transportPosition: Double { pendingSeekPosition ?? currentTime }
    private var canSavePosition: Bool {
        pendingSeekPosition == nil && playbackError == nil && player?.currentItem?.status == .readyToPlay &&
        currentTime.isFinite && currentTime >= 0
    }

    private var sleepObserver: AnyCancellable?
    private var momentsObserver: AnyCancellable?

    private var soundCheckObserver: AnyCancellable?

    private init() {
        soundCheckObserver = NotificationCenter.default.publisher(for: .cueSoundCheckChanged).sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player, let file = self.file, let key = self.progressKey else { return }
                SoundCheck.apply(to: player, identifier: key, localURL: AudioFileService.shared.resolveURL(for: file))
            }
        }
        // A moment named, renamed or removed (here, on the Moments page or by sync) while paused.
        momentsObserver = BookmarkManager.shared.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshCurrentMoment() }
        }
        sleepObserver = NotificationCenter.default.publisher(for: .cueSleepTimerFired)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let player = self.player, self.isPlaying else { return }
                    SleepTimer.fadeOutAndPause(player) {
                        if let key = self.progressKey { player.volume = SoundCheck.volume(for: key) }
                        self.isPlaying = false
                        self.saveProgress()
                        self.updateNowPlayingInfo()
                    }
                }
            }
    }

    var progress: Double { duration > 0 ? min(max(currentTime / duration, 0), 1) : 0 }
    private var progressKey: String? { file.map { "audio_\($0.id)" } }

    // MARK: - Handoff

    /// Takes over a player whose view is closing while it plays.
    func adopt(player: AVPlayer, file: AudioFile, allFiles: [AudioFile], accessedURL: URL?) {
        stop()
        currentMoment = BookmarkManager.shared.currentNamedMoment(videoIdentifier: "audio_\(file.id)",
                                                                  at: player.currentTime().seconds)
        self.player = player
        self.file = file
        self.allFiles = allFiles
        self.accessedURL = accessedURL
        let actualDuration = player.currentItem?.duration.seconds ?? 0
        duration = actualDuration.isFinite && actualDuration > 0 ? actualDuration : file.duration
        currentTime = player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0
        lastSavedTime = currentTime
        isPlaying = player.rate > 0 || player.timeControlStatus != .paused
        observe(player)
        installRemoteCommands()
        updateNowPlayingInfo()
        sessionLog.info("Continuing \(file.title, privacy: .public) in the background")
    }

    /// Returns the live player for `file` to a reopened full player, which then owns it again.
    func takeBack(_ file: AudioFile) -> (player: AVPlayer, accessedURL: URL?, pendingPosition: Double?, playIntent: Bool, error: String?)? {
        guard let player, self.file?.id == file.id else { return nil }
        SleepTimer.shared.interruptFade()
        let position = player.currentTime().seconds
        let loggedPosition = position.isFinite && position >= 0 && position < Double(Int.max) ? Int(position) : 0
        sessionLog.info("Full player took back \(file.title, privacy: .public) at \(loggedPosition)s")
        let url = accessedURL
        let pending = pendingSeekPosition
        let intent = retryPlayIntent ?? isPlaying
        let error = playbackError
        release(keepPlaying: true)
        return (player, url, pending, intent, error)
    }

    /// Ends background playback (another mix or a video starts, or the user closes it).
    func stop() {
        videoReopenRequest = nil
        guard player != nil else { return }
        if let key = progressKey {
            CueHandoff.shared.stop(identifier: key)
            HighlightsMode.shared.stop(identifier: key)
        }
        sessionLog.info("Stopping background playback of \(self.file?.title ?? "", privacy: .public)")
        saveProgress()
        // The flush in release() writes PlaybackStateManager's pending state; make it the
        // current position (a seek since the last tick would otherwise be overwritten).
        savePlaybackState(playing: false)
        player?.pause()
        release(keepPlaying: false)
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func release(keepPlaying: Bool) {
        cancelPendingSeek()
        pendingSeekPosition = nil
        playbackError = nil
        retryPlayIntent = nil
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        rateObserver?.invalidate()
        rateObserver = nil
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        removeRemoteCommands()
        player = nil
        if !keepPlaying { PlaybackStateManager.shared.saveImmediately() }
        file = nil
        currentMoment = nil
        isPlaying = false
        isExpanded = false
        accessedURL = keepPlaying ? nil : accessedURL
    }

    // MARK: - Queue

    /// Mixes to play next, in order, ahead of the list a mix was started from.
    @Published private(set) var queue: [AudioFile] = []

    func enqueue(_ file: AudioFile, next: Bool) {
        queue.removeAll { $0.id == file.id }
        if next { queue.insert(file, at: 0) } else { queue.append(file) }
        sessionLog.info("\(next ? "Play next" : "Queued"): \(file.title, privacy: .public)")
    }

    func removeFromQueue(_ file: AudioFile) { queue.removeAll { $0.id == file.id } }

    /// The next queued mix (removed from the queue), if any.
    func dequeueNext() -> AudioFile? {
        queue.isEmpty ? nil : queue.removeFirst()
    }

    // MARK: - Video mixes

    /// Latest position of the catalog video on screen (reported by its player each tick).
    private var videoState: (itemID: String, time: TimeInterval, playing: Bool)?
    private var videoReopenRequest: (item: CatalogMediaItem, position: Double, playing: Bool, error: String?)?

    /// Transfer a requested position to the video view without making it durable progress.
    @discardableResult
    func prepareVideoReopen(_ item: CatalogMediaItem) -> Bool {
        guard player != nil, item.kind == .video,
              file?.catalogItem?.id == item.id,
              file?.catalogItem?.hasSameContent(as: item) == true else { return false }
        let position = pendingSeekPosition ?? currentTime
        guard position.isFinite, position >= 0, position < Double(Int64.max) / 600 else { return false }
        let request = (item: item, position: position, playing: retryPlayIntent ?? isPlaying, error: playbackError)
        stop()
        videoReopenRequest = request
        return true
    }

    func consumeVideoReopen(_ item: CatalogMediaItem) -> (position: Double, playing: Bool, error: String?)? {
        defer { videoReopenRequest = nil }
        guard let request = videoReopenRequest, request.item.id == item.id,
              request.item.hasSameContent(as: item) else { return nil }
        return (request.position, request.playing, request.error)
    }

    func noteVideo(_ item: CatalogMediaItem, time: TimeInterval, playing: Bool) {
        videoState = (item.id, time, playing)
    }

    /// When a catalog video closes while playing, keep listening: a new audio-only player
    /// continues from the same second in the mini player.
    @discardableResult
    func continueVideoAsAudio(_ item: CatalogMediaItem) -> Bool {
        guard let state = videoState, state.itemID == item.id, state.playing, item.kind == .video,
              state.time.isFinite, state.time >= 0, state.time < Double(Int64.max) / 600,
              state.time < item.duration - 10 else { return false }
        videoState = nil
        let player = CuePlaybackPlayer(playerItem: CatalogMediaTransfer.shared.playerItem(for: item))
        player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        adopt(player: player, file: item.audioFile, allFiles: [item.audioFile], accessedURL: nil)
        // Same level as the video had: a loud set mustn't jump to full volume as it goes to audio.
        SoundCheck.apply(to: player, identifier: item.libraryID, localURL: CatalogMediaTransfer.shared.localURL(for: item))
        isPlaying = true
        seek(to: state.time)
        return true
    }

    /// The background mix is a video: reopening shows the video player, not the audio one.
    var isVideo: Bool { file?.catalogItem?.kind == .video }

    // MARK: - Transport

    func togglePlay() {
        if playbackError != nil { retryPlayback(); return }
        setPlaybackIntent(!isPlaying)
    }

    private func setPlaybackIntent(_ shouldPlay: Bool) {
        guard let player else { return }
        SleepTimer.shared.interruptFade()
        isPlaying = shouldPlay
        if retryPlayIntent != nil { retryPlayIntent = shouldPlay }
        if shouldPlay, playbackError != nil { retryPlayback(); return }
        // Stopped at the very end (sleep timer "end of mix"): play from the top.
        if shouldPlay, pendingSeekPosition == nil, duration > 0, currentTime >= duration - 1 { seek(to: 0) }
        if shouldPlay, pendingSeekPosition == nil, playbackError == nil { player.play() }
        else { player.pause() }
        saveProgress()
        savePlaybackState(playing: shouldPlay)
        updateNowPlayingInfo()
    }

    func seek(to seconds: TimeInterval) {
        guard seconds.isFinite, abs(seconds) < Double(Int64.max) / 600,
              let player, let item = player.currentItem else { return }
        cancelPendingSeek()
        if let intent = retryPlayIntent { isPlaying = intent }
        retryPlayIntent = nil
        playbackError = nil
        pendingSeekPosition = max(0, seconds)
        player.pause()
        if item.status == .readyToPlay { completePendingSeek(player) }
        else { observeSeekReadiness(player) }
        updateNowPlayingInfo()
    }

    private func cancelPendingSeek() {
        seekGeneration = UUID()
        seekWatchdog?.cancel()
        seekWatchdog = nil
        seekStatusObserver?.invalidate()
        seekStatusObserver = nil
        player?.currentItem?.cancelPendingSeeks()
    }

    private func observeSeekReadiness(_ observed: AVPlayer) {
        guard player === observed, let item = observed.currentItem else { return }
        let generation = seekGeneration
        seekWatchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            failPendingSeek(observed, generation: generation, message: "Couldn’t prepare this mix. Retry playback.")
        }
        seekStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak observed] item, _ in
            DispatchQueue.main.async {
                guard let observed, self.player === observed, observed.currentItem === item,
                      self.seekGeneration == generation, self.pendingSeekPosition != nil else { return }
                if item.status == .readyToPlay { self.completePendingSeek(observed) }
                else if item.status == .failed {
                    self.failPendingSeek(observed, generation: generation, message: "Couldn’t read this mix. Retry playback.")
                }
            }
        }
    }

    private func completePendingSeek(_ observed: AVPlayer) {
        guard player === observed, let requested = pendingSeekPosition,
              let item = observed.currentItem, item.status == .readyToPlay else { return }
        let length = item.duration.seconds
        if length.isFinite, length > 0 { duration = length }
        let target = length.isFinite && length > 0 ? min(requested, length) : requested
        cancelPendingSeek()
        pendingSeekPosition = target
        let generation = seekGeneration
        seekWatchdog = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            failPendingSeek(observed, generation: generation, message: "Couldn’t seek in this mix. Retry playback.")
        }
        item.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            DispatchQueue.main.async {
                guard self.player === observed, observed.currentItem === item,
                      self.seekGeneration == generation else { return }
                let actual = item.currentTime().seconds
                guard finished, item.status == .readyToPlay, actual.isFinite, actual >= 0 else {
                    self.failPendingSeek(observed, generation: generation, message: "Couldn’t seek in this mix. Retry playback.")
                    return
                }
                self.seekWatchdog?.cancel()
                self.seekWatchdog = nil
                self.pendingSeekPosition = nil
                self.retryPlayIntent = nil
                self.playbackError = nil
                self.currentTime = actual
                if self.isPlaying { observed.play() }
                self.saveProgress()
                self.savePlaybackState(playing: self.isPlaying)
                self.refreshCurrentMoment()
                self.updateNowPlayingInfo()
            }
        }
    }

    private func failPendingSeek(_ observed: AVPlayer, generation: UUID, message: String) {
        guard player === observed, seekGeneration == generation, pendingSeekPosition != nil else { return }
        cancelPendingSeek()
        retryPlayIntent = isPlaying
        isPlaying = false
        playbackError = message
        observed.pause()
        updateNowPlayingInfo()
    }

    func retryPlayback() {
        guard let file, let player else { return }
        let requested = pendingSeekPosition ?? currentTime
        let target = requested.isFinite && requested >= 0 && requested < Double(Int64.max) / 600 ? requested : 0
        let intent = retryPlayIntent ?? isPlaying
        cancelPendingSeek()
        player.pause()
        guard let url = AudioFileService.shared.resolveURL(for: file) else {
            retryPlayIntent = intent
            isPlaying = false
            playbackError = "Couldn’t open this mix. Try again or reimport it."
            updateNowPlayingInfo()
            return
        }
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = url.startAccessingSecurityScopedResource() ? url : nil
        let item = file.catalogItem.map { CatalogMediaTransfer.shared.playerItem(for: $0) } ?? AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        observeEnd(of: item)
        SoundCheck.apply(to: player, identifier: progressKey ?? file.id, localURL: url)
        retryPlayIntent = intent
        seek(to: target)
    }

    /// Saves (or removes) a moment at the current position, like the full player's heart.
    /// Counts explicit heart taps (the mini player's haptic follows this, not playback).
    @Published private(set) var momentToggles = 0

    func toggleMoment() {
        guard canSavePosition, let key = progressKey else { return }
        momentToggles += 1
        let moments = BookmarkManager.shared
        if moments.hasBookmark(videoIdentifier: key, timestamp: currentTime) {
            moments.removeBookmark(videoIdentifier: key, timestamp: currentTime)
        } else {
            moments.addBookmark(videoIdentifier: key, timestamp: currentTime)
        }
    }

    var isOnMoment: Bool {
        guard let key = progressKey else { return false }
        return BookmarkManager.shared.hasBookmark(videoIdentifier: key, timestamp: currentTime)
    }

    // MARK: - Observation

    private func observe(_ player: AVPlayer) {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600),
                                                      queue: .main) { [weak self, weak player] _ in
            MainActor.assumeIsolated {
                guard let self, let player, self.player === player else { return }
                self.tick(player.currentTime())
            }
        }
        rateObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self, self.player === player, self.pendingSeekPosition == nil,
                      self.playbackError == nil, player.currentItem?.status != .failed else { return }
                let playing = player.timeControlStatus != .paused
                guard self.isPlaying != playing else { return }
                self.isPlaying = playing
                self.updateNowPlayingInfo()
            }
        }
        observeEnd(of: player.currentItem)
    }

    private func observeEnd(of item: AVPlayerItem?) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        guard let item else { return }
        itemStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            DispatchQueue.main.async {
                guard let self, let player = self.player, player.currentItem === observed,
                      observed.status == .failed, self.playbackError == nil else { return }
                if self.pendingSeekPosition == nil {
                    let position = self.currentTime
                    self.pendingSeekPosition = position.isFinite && position >= 0 && position < Double(Int64.max) / 600 ? position : 0
                }
                self.failPendingSeek(player, generation: self.seekGeneration, message: "Couldn’t read this mix. Retry playback.")
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: item, queue: .main) { [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, self.player?.currentItem === item,
                      self.pendingSeekPosition == nil, self.playbackError == nil else { return }
                self.advance()
            }
        }
    }

    private func tick(_ time: CMTime) {
        guard canSavePosition, let player else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds >= 0 else { return }
        let length = player.currentItem?.duration.seconds ?? 0
        if length.isFinite, length > 0 { duration = length }
        currentTime = seconds
        if let file {
            PlaybackStateManager.shared.saveAudioFilePlayback(file: file, position: seconds, isPlaying: isPlaying)
            ListeningLog.shared.observe(mix: "audio_\(file.id)", title: file.title, position: seconds, playing: isPlaying)
            CueHandoff.shared.update(identifier: "audio_\(file.id)", title: file.title, position: seconds)
            if let jump = HighlightsMode.shared.jumpTarget(identifier: "audio_\(file.id)", time: seconds) {
                SleepTimer.shared.noteJump(identifier: "audio_\(file.id)", to: jump)
                seek(to: jump)
                return
            }
            if isPlaying { SleepTimer.shared.checkTrackEnd(identifier: "audio_\(file.id)", time: seconds) }
        }
        if abs(seconds - lastSavedTime) >= 10 { saveProgress() }
        refreshCurrentMoment()
    }

    private func refreshCurrentMoment() {
        guard let key = progressKey else { return }
        let moment = BookmarkManager.shared.currentNamedMoment(videoIdentifier: key, at: currentTime)
        if moment != currentMoment { currentMoment = moment; updateNowPlayingInfo() }
    }
    /// The named moment playing now (mini player and lock-screen subtitle).
    @Published private(set) var currentMoment: String?

    private func saveProgress() {
        guard canSavePosition, let key = progressKey else { return }
        // A finished mix starts from the top next time.
        let position = duration > 0 && currentTime >= duration - 10 ? 0 : currentTime
        BookmarkManager.shared.savePlaybackProgress(videoIdentifier: key, timestamp: position)
        lastSavedTime = currentTime
    }

    private func savePlaybackState(playing: Bool) {
        guard canSavePosition, let file else { return }
        PlaybackStateManager.shared.saveAudioFilePlayback(file: file, position: currentTime, isPlaying: playing)
    }

    /// End of a mix: continue with the next one in the list it was started from.
    private func advance() {
        saveProgress()
        if let key = progressKey { HighlightsMode.shared.stop(identifier: key) }
        if SleepTimer.shared.consumeEndOfMix() || (!CuePreferences.autoplayNext && queue.isEmpty) {
            // Fell asleep: stay on this mix, paused, so the mini player can pick it up.
            player?.pause()
            isPlaying = false
            updateNowPlayingInfo()
            return
        }
        guard let file, let player else { stop(); return }
        let next: AudioFile
        if let queued = dequeueNext() {
            next = queued
        } else if let index = allFiles.firstIndex(where: { $0.id == file.id }), index + 1 < allFiles.count {
            next = allFiles[index + 1]
        } else {
            sessionLog.info("Reached the end of the list")
            stop()
            return
        }
        guard let url = AudioFileService.shared.resolveURL(for: next) else { stop(); return }
        cancelPendingSeek()
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = url.startAccessingSecurityScopedResource() ? url : nil
        let item = next.catalogItem.map { CatalogMediaTransfer.shared.playerItem(for: $0) } ?? AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        SoundCheck.apply(to: player, identifier: "audio_\(next.id)", localURL: url)
        self.file = next
        currentMoment = nil
        duration = next.duration
        currentTime = 0
        lastSavedTime = 0
        observeEnd(of: item)
        let resume = BookmarkManager.shared.getPlaybackProgress(videoIdentifier: "audio_\(next.id)")
        let target = resume.isFinite && resume < Double(Int64.max) / 600 && resume > 5 && resume < next.duration - 10 ? resume : 0
        // Ease in rather than start at full volume right after the last mix's ending.
        PlaybackFade.fadeIn(player) { SoundCheck.volume(for: "audio_\(next.id)") }
        isPlaying = true
        seek(to: target)
        sessionLog.info("Up next: \(next.title, privacy: .public)")
    }

    // MARK: - Lock screen

    private let commands: [MPRemoteCommand] = {
        let center = MPRemoteCommandCenter.shared()
        return [center.playCommand, center.pauseCommand, center.togglePlayPauseCommand,
                center.skipForwardCommand, center.skipBackwardCommand,
                center.nextTrackCommand, center.previousTrackCommand, center.changePlaybackPositionCommand,
                center.stopCommand, center.bookmarkCommand]
    }()

    private func removeRemoteCommands() {
        commands.forEach { $0.removeTarget(nil) }
    }

    private func installRemoteCommands() {
        removeRemoteCommands()
        let center = MPRemoteCommandCenter.shared()
        commands.forEach { $0.isEnabled = true }
        // A closed video player may have left a stop target behind; the session has no stop.
        center.stopCommand.isEnabled = false
        // Same intervals as the full player: minutes, not seconds, suit hour-long mixes.
        center.skipForwardCommand.preferredIntervals = [300, 900]
        center.skipBackwardCommand.preferredIntervals = [300, 900]
        center.playCommand.addTarget(handler: Self.onMain { session in
            session.setPlaybackIntent(true)
            return .success
        })
        center.pauseCommand.addTarget(handler: Self.onMain { session in
            session.setPlaybackIntent(false)
            return .success
        })
        center.togglePlayPauseCommand.addTarget(handler: Self.onMain { $0.togglePlay(); return .success })
        center.skipForwardCommand.addTarget(handler: Self.onMain { $0.seek(to: $0.transportPosition + 900); return .success })
        center.skipBackwardCommand.addTarget(handler: Self.onMain { $0.seek(to: $0.transportPosition - 900); return .success })
        // AirPods double/triple tap, as in the full player: moment to moment, else 5 minutes.
        center.nextTrackCommand.addTarget(handler: Self.onMain { $0.jumpTrack(forward: true); return .success })
        center.previousTrackCommand.addTarget(handler: Self.onMain { $0.jumpTrack(forward: false); return .success })
        // "Save Moment" where the system offers a bookmark action (Watch, car, accessories).
        center.bookmarkCommand.localizedTitle = "Save Moment"
        center.bookmarkCommand.localizedShortTitle = "Moment"
        center.bookmarkCommand.addTarget(handler: Self.onMain { session in
            if !session.isOnMoment { session.toggleMoment() }
            return .success
        })
        center.changePlaybackPositionCommand.addTarget(handler: Self.onMain(event: { session, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            session.seek(to: event.positionTime)
            return .success
        }))
    }

    private func jumpTrack(forward: Bool) {
        let target = progressKey.flatMap { BookmarkManager.shared.trackTarget(videoIdentifier: $0, from: transportPosition, forward: forward) }
        seek(to: target ?? transportPosition + (forward ? 300 : -300))
    }

    /// Built outside the main actor so MediaPlayer can call it from any thread.
    nonisolated private static func onMain(
        _ body: @escaping @MainActor (NowPlayingSession) -> MPRemoteCommandHandlerStatus
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        onMain(event: { session, _ in body(session) })
    }

    nonisolated private static func onMain(
        event body: @escaping @MainActor (NowPlayingSession, MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            let run: @MainActor () -> MPRemoteCommandHandlerStatus = {
                guard NowPlayingSession.shared.file != nil else { return .noActionableNowPlayingItem }
                return body(NowPlayingSession.shared, event)
            }
            if Thread.isMainThread { return MainActor.assumeIsolated { run() } }
            return DispatchQueue.main.sync { MainActor.assumeIsolated { run() } }
        }
    }

    private func updateNowPlayingInfo() {
        guard let file else { return }
        var info = NowPlayingMetadata.info(title: file.title, artist: file.artist, moment: currentMoment)
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying && pendingSeekPosition == nil && playbackError == nil ? 1.0 : 0.0
        info[MPMediaItemPropertyArtwork] = GeneratedMixArtwork.mediaArtwork(for: file)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

}
