//
//  MacPlayer.swift
//  CueMac
//
//  One AVPlayer for the window: resume, seeking and moments.
//

import AppKit
import AVFoundation
import Combine
import OSLog

private let playerLog = Logger(subsystem: "Cue.Mac", category: "Player")

/// The playhead, published separately so the 4 Hz tick only redraws the views that show
/// it (scrubber, time label, moments panel) rather than everything observing the player.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published fileprivate(set) var time: TimeInterval = 0
}

@MainActor
final class MacPlayer: ObservableObject {
    static let skipInterval: TimeInterval = 6 * 60
    let player = AVPlayer()
    let clock = PlaybackClock()
    private lazy var nowPlaying = MacNowPlaying(player: self)

    @Published private(set) var mix: MacMix? {
        didSet {
            guard oldValue?.id != mix?.id else { return }
            currentMoment = nil
            trackIDTask?.cancel()
            trackID = nil
            if let old = oldValue { HighlightsMode.shared.stop(identifier: old.id) }
            // The end-of-track timer belonged to the old mix's tracklist.
            if case .endOfTrack = sleepTimer { cancelSleepTimer() }
            refreshMoments()
        }
    }
    var currentTime: TimeInterval {
        get { clock.time }
        set { if clock.time != newValue { clock.time = newValue }; refreshMomentState() }
    }
    /// Cached so views don't filter and sort every bookmark on each render.
    @Published private(set) var momentsForCurrentMix: [VideoBookmark] = []
    @Published private(set) var isOnMoment = false
    /// The named moment the playhead is in (named moments act as a tracklist).
    @Published private(set) var currentMoment: String?
    /// Back in the library while the mix keeps playing (bottom now-playing bar).
    @Published var isMinimized = false

    /// A text field (e.g. naming a moment) is open: plain-key playback shortcuts must not
    /// steal its typing.
    @Published var isEditingText = false
    @Published private(set) var duration: TimeInterval = 0
    /// The listener's volume (the slider). Playback volume is this × the Sound Check gain.
    @Published private(set) var userVolume: Float = UserDefaults.standard.object(forKey: "macUserVolume") as? Float ?? 1
    private var soundCheckGain: Float = 1

    func setUserVolume(_ value: Float) {
        userVolume = min(max(value, 0), 1)
        UserDefaults.standard.set(userVolume, forKey: "macUserVolume")
        player.volume = userVolume * soundCheckGain
    }
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    /// Visuals are allowed only after the loaded asset is confirmed to be audio-only.
    @Published private(set) var canShowVisualizations = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var toast: String?
    /// Non-nil while an iCloud mix downloads; the inner value is nil when the fraction is unknown.
    @Published private(set) var download: Double??
    /// After a mix ends: the next one on the same shelf, and when it starts on its own.
    @Published private(set) var upNext: (mix: MacMix, startsAt: Date)?
    private var upNextTask: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?
    private weak var library: MacLibrary?

    private let moments = BookmarkManager.shared
    private var timeObserver: Any?
    private var lastSavedTime: TimeInterval = 0
    private var openGeneration = 0
    private var toastTask: Task<Void, Never>?
    private var bookmarksObserver: AnyCancellable?
    private var namesObserver: AnyCancellable?
    /// A Photos request for the mix being opened; cancelled when the user backs out.
    private var assetLoad: Task<AVAsset?, Never>?
    /// Chase-seek: at most one seek in flight; drags only keep the latest target.
    private var seekTarget: (time: CMTime, precise: Bool)?
    private var isSeeking = false
    private var seekGeneration = 0
    private var seekTask: Task<Void, Never>?
    private var seekItem: AVPlayerItem?
    private var playbackActivity: NSObjectProtocol?
    #if DEBUG
    var playbackIsSeeking: Bool { isSeeking }
    #endif

    init() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveProgress() }
        }
        NotificationCenter.default.addObserver(forName: .cueWillQuit, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveProgress() }
        }
        NotificationCenter.default.addObserver(forName: .cueMediaAliasesDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMoments() }
        }
        // Moments can change underneath the player (another device's sync, the library's Moments page).
        bookmarksObserver = moments.$bookmarks.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMoments() }
        }
        // Names change without touching `bookmarks` (renames, sync), also while paused.
        namesObserver = moments.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshCurrentMoment() }
        }
    }

    // MARK: - Opening

    /// `keepMinimized`: autoplay continuing in the background shouldn't take over the window.
    func open(_ requested: MacMix, at start: TimeInterval? = nil, library: MacLibrary, keepMinimized: Bool = false) async {
        interruptSleepFade() // opening a mix by hand: the listener is awake
        var mix = requested
        // Opened by hand: it no longer needs to wait in the queue.
        queue.removeAll { $0.id == mix.id }
        if self.mix?.id == mix.id, !isLoading, errorMessage == nil, player.currentItem?.status == .readyToPlay {
            cancelUpNext()
            if !keepMinimized { isMinimized = false }
            if let start { seek(to: start) }
            play()
            return
        }
        saveProgress()
        assetLoad?.cancel()
        resetSeeking()
        cancelUpNext()
        if !keepMinimized { isMinimized = false }
        self.library = library
        openGeneration += 1
        let generation = openGeneration

        canShowVisualizations = false
        player.pause()
        setPlaybackIntent(false)
        player.replaceCurrentItem(with: nil)
        self.mix = mix
        duration = mix.duration
        errorMessage = nil
        isLoading = true
        library.markPlayed(mix)

        let resume = start ?? moments.getPlaybackProgress(videoIdentifier: mix.id)
        currentTime = resume
        lastSavedTime = resume
        playerLog.info("Opening \(mix.title) at \(formatClock(resume))")

        if mix.isInCloud {
            download = .some(nil)
            let downloaded = await library.download(mix, progress: { [weak self] fraction in
                guard let self, generation == self.openGeneration else { return }
                self.download = .some(fraction)
            }, shouldContinue: { [weak self] in generation == self?.openGeneration })
            guard generation == openGeneration else { return }
            download = nil
            guard let downloaded else {
                isLoading = false
                errorMessage = "Couldn’t download this mix from iCloud. Check your connection and try again."
                return
            }
            mix = downloaded
            self.mix = downloaded
            duration = downloaded.duration
        }

        // Server mixes play the offline transfer's own item: the same bytes it is saving (or the
        // verified local file once saved), never a second stream. It retains its resource loader,
        // so it must be used as-is rather than re-wrapped.
        if mix.isServer {
            await MacServerLibrary.shared.prepareForPlayback()
            guard generation == openGeneration else { return }
        }
        let serverItem: AVPlayerItem? = mix.serverItem.map { item in
            if let backup = MacMusicBackup.shared.localURL(for: mix) { return AVPlayerItem(url: backup) }
            return CatalogMediaTransfer.shared.playerItem(for: item)
        }
        let loaded: AVAsset?
        if let serverItem {
            loaded = serverItem.asset
        } else {
            let requestedMix = mix
            let load = Task {
                await MacPlaybackDeadline.value(timeout: 120, shouldContinue: { [weak self] in
                    generation == self?.openGeneration
                }) { await library.asset(for: requestedMix) }
            }
            assetLoad = load
            loaded = await load.value
        }
        guard let asset = loaded else {
            guard generation == openGeneration else { return }
            isLoading = false
            errorMessage = "Couldn’t load this mix. If it’s in iCloud, check your connection and try again."
            return
        }
        guard generation == openGeneration else { return }

        // Inventory rows can appear before their duration probe finishes. Use the
        // actual local asset length before clamping a saved position or showing progress.
        if !mix.isServer {
            let actualDuration = await MacPlaybackDeadline.value(timeout: 15, shouldContinue: { [weak self] in
                generation == self?.openGeneration
            }) { (try? await asset.load(.duration))?.seconds }
            guard generation == openGeneration else { return }
            guard let actualDuration, actualDuration.isFinite, actualDuration > 0 else {
                isLoading = false
                errorMessage = "Couldn’t read this mix. Check that the file is available and try again."
                return
            }
            mix.duration = actualDuration
            self.mix = mix
            duration = actualDuration
        }

        let item = serverItem ?? AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        observeEnd(of: item)
        applySoundCheck(for: mix, asset: asset, generation: generation)
        if !(await MacServerLibrary.isPlayable(item, in: player)) {
            guard generation == openGeneration else { return }
            isLoading = false
            errorMessage = mix.isServer
                ? "Couldn’t reach the Cue server. Check your connection and try again."
                : "Couldn’t play this mix. Check that the file is available and try again."
            return
        }
        guard generation == openGeneration else { return }

        // Library metadata can be stale or inferred from a file extension. Never cover a
        // video track with the synth, and keep visuals off if track inspection fails.
        var audioOnly = false
        if !mix.hasVideo {
            audioOnly = await MacPlaybackDeadline.value(timeout: 5, shouldContinue: { [weak self] in
                generation == self?.openGeneration
            }) { (try? await asset.loadTracks(withMediaType: .video))?.isEmpty } == true
        }
        guard generation == openGeneration else { return }
        if resume > 1, resume < mix.duration - 5 {
            let restored = await MacPlaybackDeadline.value(timeout: 15, shouldContinue: { [weak self] in
                generation == self?.openGeneration
            }) {
                await item.seek(to: CMTime(seconds: resume, preferredTimescale: 600),
                                toleranceBefore: .zero, toleranceAfter: .zero)
            }
            guard generation == openGeneration else { return }
            guard restored == true else {
                item.cancelPendingSeeks()
                isLoading = false
                errorMessage = "Couldn’t restore your position in this mix. Try again."
                return
            }
        }
        guard generation == openGeneration else { return }
        isLoading = false
        canShowVisualizations = audioOnly
        play()
        nowPlaying.update(library: library)
    }

    func close() {
        interruptSleepFade()
        if let mix {
            CueHandoff.shared.stop(identifier: mix.id)
            if HighlightsMode.shared.isOn(for: mix.id) { HighlightsMode.shared.stop() }
        }
        saveProgress()
        assetLoad?.cancel()
        assetLoad = nil
        resetSeeking()
        cancelUpNext()
        isMinimized = false
        openGeneration += 1
        download = nil
        canShowVisualizations = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        mix = nil
        isLoading = false
        errorMessage = nil
        setPlaybackIntent(false)
        nowPlaying.update()
        MomentsSyncClient.shared.requestSync(immediate: false)
    }

    // MARK: - Transport

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        guard mix != nil, !isLoading, errorMessage == nil,
              player.currentItem?.status == .readyToPlay else { return }
        cancelUpNext()
        interruptSleepFade()
        setPlaybackIntent(true)
        if duration > 0, currentTime >= duration - 0.5 { seek(to: 0) }
        if !isSeeking { player.play() }
        nowPlaying.update()
    }

    func pause() {
        cancelUpNext()
        interruptSleepFade()
        setPlaybackIntent(false)
        player.pause()
        saveProgress()
        MomentsSyncClient.shared.requestSync(immediate: false)
        nowPlaying.update()
    }

    /// Intent survives buffering and the temporary pause needed to decode a seek.
    /// Keep macOS from throttling media work when the window is behind another app.
    private func setPlaybackIntent(_ playing: Bool) {
        if isPlaying != playing { isPlaying = playing }
        if playing, playbackActivity == nil {
            playbackActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep], reason: "Playing a Cue mix")
        } else if !playing, let activity = playbackActivity {
            ProcessInfo.processInfo.endActivity(activity)
            playbackActivity = nil
        }
    }

    func seek(to seconds: TimeInterval, precise: Bool = true) {
        guard seconds.isFinite, duration.isFinite, duration > 0, mix != nil,
              !isLoading, errorMessage == nil,
              player.currentItem?.status == .readyToPlay else { return }
        cancelUpNext()
        let target = min(max(0, seconds), max(duration, 0))
        if precise { playerLog.debug("Seek to \(formatClock(target))") }
        currentTime = target
        if precise { nowPlaying.update() }
        seekTarget = (CMTime(seconds: target, preferredTimescale: 600), precise)
        if !isSeeking { chaseSeek() }
    }

    /// A pending target belongs to the previous item and must not land on the next one.
    private func resetSeeking() {
        seekGeneration += 1
        seekTask?.cancel()
        seekTask = nil
        seekItem?.cancelPendingSeeks()
        seekItem = nil
        seekTarget = nil
        isSeeking = false
    }

    /// Issues the latest pending seek once the previous one lands. Rapid drags and repeated
    /// arrow presses no longer cancel each other mid-flight (which showed no frames on long
    /// 4K files), and ticks can't snap the playhead back to the pre-seek time.
    private func chaseSeek() {
        guard let target = seekTarget, let item = player.currentItem else { isSeeking = false; return }
        isSeeking = true
        // Decode the destination once, without playing fragments between rapid seeks.
        // The last play/pause command decides whether playback resumes afterwards.
        player.pause()
        seekTarget = nil
        seekGeneration += 1
        let generation = seekGeneration
        let selection = openGeneration
        seekItem = item
        let tolerance = target.precise ? CMTime.zero : CMTime(seconds: 1, preferredTimescale: 600)
        seekTask = Task { [weak self] in
            let finished = await MacPlaybackDeadline.value(timeout: 15, shouldContinue: { [weak self] in
                self?.seekGeneration == generation && self?.openGeneration == selection && self?.player.currentItem === item
            }) { await item.seek(to: target.time, toleranceBefore: tolerance, toleranceAfter: tolerance) }
            guard let self, generation == self.seekGeneration,
                  selection == self.openGeneration, self.player.currentItem === item else { return }
            self.seekTask = nil
            self.seekItem = nil
            if finished != true { item.cancelPendingSeeks() }
            // A superseding drag/skip owns the next attempt, even after a cancelled seek.
            if self.seekTarget != nil { self.chaseSeek(); return }
            self.isSeeking = false
            let actual = item.currentTime().seconds
            guard finished == true, item.status == .readyToPlay,
                  actual.isFinite, actual >= 0 else {
                self.player.pause()
                self.setPlaybackIntent(false)
                self.errorMessage = "Couldn’t seek in this mix. Try again."
                self.nowPlaying.update()
                return
            }
            self.currentTime = actual
            if self.isPlaying { self.player.play() }
            self.saveProgress()
            self.nowPlaying.update()
        }
    }

    func skip(by seconds: TimeInterval) {
        // A keyframe tolerance avoids expensive sample-exact decoding of long 4K mixes.
        seek(to: currentTime + seconds, precise: false)
    }

    // MARK: - Up next

    /// Mixes chosen with "Play Next" (card menu), played before the shelf order.
    @Published private(set) var queue: [MacMix] = []

    func playNext(_ mix: MacMix) {
        queue.removeAll { $0.id == mix.id }
        queue.insert(mix, at: 0)
        showToast("Up next: \(mix.title)")
    }

    /// Playback menu → Play Next Mix Automatically (on by default).
    static let autoplayNextKey = "macAutoplayNext"

    private func observeEnd(of item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.mixDidFinish() }
        }
    }

    private func mixDidFinish() {
        setPlaybackIntent(false)
        nowPlaying.update()
        saveProgress()
        if sleepTimer == .endOfMix || fadeTask != nil {
            // Fell asleep: stay on this mix, paused.
            cancelSleepTimer()
            playerLog.info("Sleep timer: stopped at the end of the mix")
            return
        }
        guard let mix, let library else { return }
        let next: MacMix
        if let queued = queue.first {
            next = queued // chosen explicitly, so it plays even with autoplay off (removed when it starts)
        } else if UserDefaults.standard.object(forKey: Self.autoplayNextKey) as? Bool ?? true,
                  let following = Self.nextMix(after: mix, in: library) {
            next = following
        } else {
            return
        }
        playerLog.info("Finished \(mix.title); up next \(next.title)")
        let startsAt = Date().addingTimeInterval(8)
        upNext = (next, startsAt)
        upNextTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.playUpNext()
        }
    }

    /// The next mix on the shelf this one lives on (Videos or Audio, as the library orders
    /// them), falling back to everything. Nil at the end of the shelf: no wrap-around.
    static func nextMix(after mix: MacMix, in library: MacLibrary) -> MacMix? {
        for shelf in [mix.hasVideo ? library.videos : library.audioMixes, library.allMedia] {
            if let index = shelf.firstIndex(where: { $0.id == mix.id }) {
                return shelf.dropFirst(index + 1).first
            }
        }
        return nil
    }

    func playUpNext() {
        guard let next = upNext?.mix, let library else { return }
        cancelUpNext()
        let stayMinimized = isMinimized
        Task {
            await open(next, at: 0, library: library, keepMinimized: stayMinimized)
            // Ease in rather than start at full volume, unless the listener opened something else meanwhile.
            guard mix?.id == next.id else { return }
            PlaybackFade.fadeIn(player) { [weak self] in (self?.userVolume ?? 1) * (self?.soundCheckGain ?? 1) }
        }
    }

    func cancelUpNext() {
        upNextTask?.cancel()
        upNextTask = nil
        if upNext != nil { upNext = nil }
    }

    // MARK: - Sleep timer

    enum SleepTimer: Equatable {
        case at(Date)
        case endOfMix
        /// When playback runs into the next named moment (the track ends).
        case endOfTrack(TimeInterval)
    }

    /// Falling asleep to a mix: after N minutes, at the end of the mix or of the current track,
    /// playback fades out over 10 s and pauses (as on the iPhone).
    @Published private(set) var sleepTimer: SleepTimer?
    private var sleepTask: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?
    private var lastSleepTick: TimeInterval?

    func setSleepTimer(minutes: Int) {
        cancelSleepTimer()
        let deadline = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimer = .at(deadline)
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(deadline.timeIntervalSinceNow))
            guard !Task.isCancelled else { return }
            self?.fadeOutAndPause()
        }
        showToast("Sleep timer: \(minutes) min")
    }

    func setSleepAtEndOfMix() {
        cancelSleepTimer()
        sleepTimer = .endOfMix
        showToast("Sleep timer: end of this mix")
    }

    /// The next named moment after the playhead, if any (where the current track ends).
    var currentTrackEnd: TimeInterval? {
        guard let mix else { return nil }
        return moments.namedMoments(for: mix.id).first { $0.moment.timestamp > currentTime + 1 }?.moment.timestamp
    }

    func setSleepAtEndOfTrack() {
        guard let end = currentTrackEnd else {
            showToast("No named moment ahead")
            return
        }
        cancelSleepTimer()
        sleepTimer = .endOfTrack(end)
        lastSleepTick = nil
        showToast("Sleep timer: end of this track")
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimer = nil
        lastSleepTick = nil
    }

    /// On each tick: the end-of-track timer fires when playback runs into the end; skipping past
    /// it turns it off. `jumped` marks a Highlights jump (not the listener skipping).
    private func checkSleepTrackEnd(at time: TimeInterval, jumped: Bool) {
        guard case .endOfTrack(let end) = sleepTimer else { return }
        defer { lastSleepTick = time }
        guard time >= end - 0.5 else { return }
        if jumped || (lastSleepTick.map { $0 < end - 0.5 && time - $0 < 2.5 } ?? false) {
            fadeOutAndPause()
        } else {
            cancelSleepTimer()
        }
    }

    private func fadeOutAndPause() {
        sleepTimer = nil
        sleepTask = nil
        cancelUpNext() // falling asleep: nothing starts after this
        fadeTask?.cancel()
        PlaybackFade.cancel(player)
        let start = player.volume
        fadeTask = Task { [weak self] in
            for step in 1...20 {
                try? await Task.sleep(for: .seconds(0.5))
                guard let self, !Task.isCancelled else { return }
                self.player.volume = start * Float(20 - step) / 20
            }
            guard let self, !Task.isCancelled else { return }
            self.fadeTask = nil
            if self.isPlaying { self.togglePlay() }
            self.player.volume = self.userVolume * self.soundCheckGain
            playerLog.info("Sleep timer: paused")
        }
    }

    /// The listener took over during a fade: stop fading and restore the volume.
    private func interruptSleepFade() {
        guard fadeTask != nil else { return }
        fadeTask?.cancel()
        fadeTask = nil
        player.volume = userVolume * soundCheckGain
    }

    // MARK: - Highlights

    /// Plays 45 s of each moment, then the next (see HighlightsMode); again to stop.
    func toggleHighlights() {
        guard let mix else { return }
        let highlights = HighlightsMode.shared
        if highlights.isOn(for: mix.id) {
            highlights.stop()
            showToast("Highlights off")
        } else if moments.momentCount(for: mix.id) < 2 {
            showToast("Save a few moments first")
        } else if let start = highlights.start(identifier: mix.id, at: currentTime) {
            seek(to: start)
            if !isPlaying { togglePlay() }
            showToast("✨ Highlights: 45 s of each moment")
        }
    }

    // MARK: - Track ID

    /// "What's this track?": ShazamKit on the local file at the playhead.
    @Published private(set) var trackID: TrackIDState?
    private var trackIDTask: Task<Void, Never>?

    /// The mix's file on this Mac, if it has one (saved server copy or the mix's own file).
    var localFileURL: URL? {
        let url = mix?.serverItem.flatMap { MacServerLibrary.shared.localCopy(for: $0) }
            ?? (player.currentItem?.asset as? AVURLAsset)?.url
        return url?.isFileURL == true ? url : nil
    }

    func identifyTrack() {
        guard mix != nil else { return }
        guard let url = localFileURL else {
            showTrackID(.message("Only mixes saved on this Mac can be identified."), for: 4)
            return
        }
        let time = currentTime
        let generation = openGeneration
        trackID = .listening
        trackIDTask?.cancel()
        trackIDTask = Task { [weak self] in
            let outcome = await TrackIdentifier.identify(url: url, at: time)
            guard let self, !Task.isCancelled, generation == self.openGeneration else { return }
            switch outcome {
            case .match(let match): self.showTrackID(.found(match, at: time), for: 20)
            case .noMatch: self.showTrackID(.message("No match here. Try again in a moment."), for: 4)
            case .serviceUnavailable:
                self.showTrackID(.message("Track ID needs ShazamKit switched on for Cue."), for: 6)
            case .failed(let reason): self.showTrackID(.message(reason), for: 4)
            }
        }
    }

    private func showTrackID(_ state: TrackIDState, for seconds: Double) {
        trackIDTask?.cancel()
        trackID = state
        trackIDTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, self?.trackID == state else { return }
            self?.trackID = nil
        }
    }

    /// Saves the identified track as a named moment, so it joins the mix's tracklist.
    func saveIdentifiedTrack() {
        guard let mix, case .found(let match, let time) = trackID else { return }
        // Names only the moment at that second, and never replaces a name you gave it.
        guard let moment = moments.addBookmark(videoIdentifier: mix.id, timestamp: time) else {
            dismissTrackID()
            showToast("Couldn't save the moment")
            return
        }
        let existing = moments.name(for: moment)
        if existing == nil { moments.setName([match.artist, match.title].compactMap { $0 }.joined(separator: " – "), for: moment) }
        refreshMoments()
        dismissTrackID()
        showToast(existing.map { "Already saved here as “\($0)”" } ?? "♥ Saved \(match.title) at \(formatClock(time))")
    }

    func dismissTrackID() {
        trackIDTask?.cancel()
        trackID = nil
    }

    // MARK: - Sound Check

    /// After the setting changes: re-apply to the mix that's playing.
    func refreshSoundCheck() {
        guard let mix, let asset = player.currentItem?.asset else { return }
        // Switched on: measures this mix now if it never was.
        applySoundCheck(for: mix, asset: asset, generation: openGeneration)
    }

    /// Loud rips are turned down to a common level. Measured once from a local file (the
    /// saved server copy or the mix's own file), never by downloading.
    private func applySoundCheck(for mix: MacMix, asset: AVAsset, generation: Int) {
        soundCheckGain = SoundCheck.volume(for: mix.id)
        player.volume = userVolume * soundCheckGain
        guard SoundCheck.level(for: mix.id) == nil,
              let url = mix.serverItem.flatMap({ CatalogMediaTransfer.shared.localURL(for: $0) }) ?? (asset as? AVURLAsset)?.url,
              url.isFileURL else { return }
        Task { [weak self] in
            guard let gain = await SoundCheck.prepare(identifier: mix.id, url: url),
                  let self, generation == self.openGeneration else { return }
            self.soundCheckGain = gain
            if !PlaybackFade.isFading(self.player), self.fadeTask == nil { self.player.volume = self.userVolume * gain }
        }
    }

    // MARK: - Moments

    private func refreshMoments() {
        let current = mix.map { moments.bookmarks(for: $0.id) } ?? []
        if current != momentsForCurrentMix { momentsForCurrentMix = current }
        refreshMomentState()
    }

    private func refreshCurrentMoment() {
        let moment = mix.flatMap { moments.currentNamedMoment(videoIdentifier: $0.id, at: currentTime) }
        if moment != currentMoment { currentMoment = moment; nowPlaying.update() }
    }

    private func refreshMomentState() {
        let rounded = round(currentTime)
        let on = mix != nil && momentsForCurrentMix.contains { abs($0.timestamp - rounded) < 1.0 }
        if on != isOnMoment { isOnMoment = on }
    }

    func toggleMoment() {
        guard let mix else { return }
        if isOnMoment {
            moments.removeBookmark(videoIdentifier: mix.id, timestamp: currentTime)
            showToast("Removed moment at \(formatClock(currentTime))")
        } else {
            moments.addBookmark(videoIdentifier: mix.id, timestamp: currentTime)
            showToast("♥ Saved moment at \(formatClock(currentTime))")
        }
        refreshMoments()
    }

    func nextMoment() {
        guard let mix else { return }
        if let next = moments.nextBookmark(videoIdentifier: mix.id, afterTimestamp: currentTime) {
            seek(to: next.timestamp)
        } else {
            showToast("No later moments")
        }
    }

    func previousMoment() {
        guard let mix else { return }
        // Like a track's previous button: within 3s of a moment, go to the one before it.
        if let previous = moments.bookmarks(for: mix.id).last(where: { $0.timestamp < currentTime - 3 }) {
            seek(to: previous.timestamp)
        } else {
            showToast("No earlier moments")
        }
    }

    // MARK: - Private

    private func tick(_ time: CMTime) {
        guard mix != nil, !isLoading, errorMessage == nil else { return }
        var nowPlayingChanged = false
        // Picture in Picture and output-route changes may control AVPlayer directly.
        // Ignore only our own temporary seek pause when reflecting those changes.
        if !isSeeking {
            let playing = player.timeControlStatus != .paused
            if isPlaying != playing { setPlaybackIntent(playing); nowPlayingChanged = true }
        }
        if let itemDuration = player.currentItem?.duration.seconds, itemDuration.isFinite, itemDuration > 0,
           itemDuration != duration {
            duration = itemDuration
            nowPlayingChanged = true
        }
        if nowPlayingChanged { nowPlaying.update() }
        // While a seek is in flight the item still reports the old time.
        guard !isSeeking else { return }
        let seconds = time.seconds
        if seconds.isFinite {
            currentTime = seconds
            if let mix {
                ListeningLog.shared.observe(mix: mix.id, title: mix.title, position: seconds,
                                            playing: isPlaying && player.timeControlStatus == .playing)
                CueHandoff.shared.update(identifier: mix.id, title: mix.title, position: seconds)
                if let jump = HighlightsMode.shared.jumpTarget(identifier: mix.id, time: seconds) {
                    checkSleepTrackEnd(at: jump, jumped: true)
                    seek(to: jump)
                } else if isPlaying {
                    checkSleepTrackEnd(at: seconds, jumped: false)
                }
                refreshCurrentMoment()
            }
        }
        if abs(currentTime - lastSavedTime) >= 5 { saveProgress() }
    }

    private func saveProgress() {
        // Zero is a real listening position after an explicit rewind. Only a usable
        // player may replace the saved position; failed preparation must retain it.
        guard let mix, !isLoading, !isSeeking, errorMessage == nil,
              player.currentItem?.status == .readyToPlay,
              currentTime.isFinite, currentTime >= 0 else { return }
        // Finished mixes start from the top next time.
        let position = duration > 0 && currentTime >= duration - 10 ? 0 : currentTime
        moments.savePlaybackProgress(videoIdentifier: mix.id, timestamp: position)
        lastSavedTime = currentTime
    }

    /// A short message over the player (the same pill as moment saves).
    func showMessage(_ message: String) { showToast(message) }

    private func showToast(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }
}
