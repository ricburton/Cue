//
//  SynthEngine.swift
//  CueMac
//
//  Owns the synth: taps the player's audio, keeps the deck of visuals and the
//  colour palette, and assembles each frame for the renderer.
//

import AppKit
import AVFoundation
import Combine
import Metal
import QuartzCore

@MainActor
final class SynthEngine: ObservableObject {
    private enum Keys {
        static let enabled = "synthEnabled"
        static let visual = "synthVisual"
        static let autoCycle = "synthAutoCycle"
        static let paletteShift = "synthPaletteShift"
    }

    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Keys.enabled) }
    }
    @Published var autoCycle: Bool {
        didSet {
            UserDefaults.standard.set(autoCycle, forKey: Keys.autoCycle)
            deck.autoCycle = autoCycle
        }
    }
    @Published private(set) var visualIndex = 0
    @Published private(set) var paletteName = ""
    /// Bumps whenever the visual or palette changes, so the name label can flash.
    @Published private(set) var labelToken = 0

    let device: MTLDevice
    let renderer: SynthRenderer
    let ring = SynthSampleRing()
    let analyzer: SynthAnalyzer
    let deck = SynthDeck()

    var visual: SynthVisual { deck.currentVisual }

    private var palette = SynthPalette.all[0]
    private var paletteBase = 0
    private var paletteShift: Int
    private weak var player: AVPlayer?
    private var itemSubscription: AnyCancellable?
    private var seekSubscription: AnyCancellable?
    private weak var tappedItem: AVPlayerItem?
    private var installedMix: AVAudioMix?
    private var mixID: String?
    private var mixSeed: Float = 0.5
    private var clock: Double = 0
    private var driveClock: Double = 0
    private var bassClock: Double = 0
    private var lastHostTime: CFTimeInterval?
    private var itemStartClock: Double = 0
    private var features = SynthFeatures()
    private var scripted: SynthFeatures?
    private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private var accessibilityObserver: NSObjectProtocol?
    // Continuous beat count across audio sources (live analysis ↔ scripted) and seeks.
    private var lastRawBeat: Double?
    private var lastBeatWasLive: Bool?
    private var lastBeatPhase: Float = 0
    private var beatOffset: Double = 0
    private var lastBeatOut: Double = 0
    // Spectrum history (newest row first) and its scroll phase.
    private var history = [UInt8](repeating: 0, count: SynthSlots.historyRows * SynthSlots.spectrumBins)
    private var historyPhase: Double = 0
    private var historyDirty = true
    private var historyCount = 0
    // Bursts: one per kick, or a slow pulse of their own when the music has no drums.
    private var burstIndex: Double = 0
    private var sinceBurst: Double = 10
    private var nextIdleBurst: Double = 1.8
    private var burstFired = false

    init?(libraryURL: URL? = nil, asyncPipelines: Bool = true) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let renderer = SynthRenderer(device: device, libraryURL: libraryURL, asyncPipelines: asyncPipelines) else {
            synthLog.error("Metal unavailable; synth disabled")
            return nil
        }
        self.device = device
        self.renderer = renderer
        analyzer = SynthAnalyzer(ring: ring)
        let defaults = UserDefaults.standard
        // Respect Reduce Motion: the synth starts off there until the user turns it on.
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        autoCycle = defaults.bool(forKey: Keys.autoCycle)
        paletteShift = defaults.integer(forKey: Keys.paletteShift)
        deck.autoCycle = autoCycle
        let saved = defaults.string(forKey: Keys.visual).flatMap(SynthVisuals.index(of:)) ?? 0
        deck.select(saved, time: 0, cut: true)
        visualIndex = deck.current
        applyPalette()
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        }
    }

    // MARK: - Player and mix

    /// Follows a player while the synth is on screen: taps each current item's audio.
    func bind(to player: AVPlayer) {
        guard self.player !== player || itemSubscription == nil else { return }
        unbind()
        self.player = player
        itemSubscription = player.publisher(for: \.currentItem)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] item in self?.itemChanged(item) }
    }

    /// Stops following the player and removes the tap this engine installed.
    func unbind() {
        itemSubscription = nil
        seekSubscription = nil
        removeTap()
        player = nil
    }

    private func removeTap() {
        if let item = tappedItem, let mix = installedMix, item.audioMix === mix { item.audioMix = nil }
        tappedItem = nil
        installedMix = nil
    }

    private func itemChanged(_ item: AVPlayerItem?) {
        removeTap()
        ring.bumpGeneration()
        itemStartClock = clock
        // A seek is a discontinuity for the analyzer: re-find the beat grid from the new position.
        seekSubscription = item.map {
            NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification, object: $0)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.ring.bumpGeneration() }
        }
        guard let item else { return }
        let ring = ring
        Task {
            guard let mix = await SynthAudioTap.attach(to: item, ring: ring) else { return }
            if self.player?.currentItem === item {
                self.tappedItem = item
                self.installedMix = mix
            } else if item.audioMix === mix {
                item.audioMix = nil
            }
        }
    }

    /// Call when the open mix changes: each mix starts on its own colours.
    func setMix(id: String?, title: String) {
        guard id != mixID else { return }
        mixID = id
        guard let id else { return }
        var rng = SynthRandom(string: id)
        paletteBase = rng.int(SynthPalette.all.count)
        mixSeed = rng.float()
        deck.reseed(rng.next())
        applyPalette()
        renderer.clearHistory()
    }

    // MARK: - Flicking through

    func select(_ index: Int) {
        deck.select(index, time: clock)
        visualChanged()
    }

    func nextVisual() { step(1) }
    func previousVisual() { step(-1) }

    private func step(_ delta: Int) {
        guard !isKeyRepeat else { return }
        deck.step(delta, time: clock)
        visualChanged()
    }

    func nextPalette() {
        guard !isKeyRepeat else { return }
        paletteShift = (paletteShift + 1) % SynthPalette.all.count
        UserDefaults.standard.set(paletteShift, forKey: Keys.paletteShift)
        applyPalette()
        labelToken += 1
    }

    /// A held key shouldn't race through the deck. (`isARepeat` is only valid on key events.)
    private var isKeyRepeat: Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
        return event.isARepeat
    }

    private func visualChanged() {
        visualIndex = deck.current
        UserDefaults.standard.set(deck.currentVisual.key, forKey: Keys.visual)
        labelToken += 1
    }

    private func applyPalette() {
        palette = SynthPalette.all[(paletteBase + paletteShift) % SynthPalette.all.count]
        paletteName = palette.name
    }

    /// Harness: fix the palette.
    func setPalette(index: Int) {
        palette = SynthPalette.all[((index % SynthPalette.all.count) + SynthPalette.all.count) % SynthPalette.all.count]
        paletteName = palette.name
    }

    // MARK: - Frames

    /// Draws one frame into the view's drawable.
    func draw(in layerTexture: MTLTexture, drawable: MTLDrawable?, hostTime: CFTimeInterval) {
        let frame = makeFrame(hostTime: hostTime)
        guard let commandBuffer = renderer.queue.makeCommandBuffer() else { return }
        renderer.encode(frame, commandBuffer: commandBuffer, output: layerTexture)
        #if DEBUG
        captureSnapshotIfDue(layerTexture, commandBuffer: commandBuffer)
        #endif
        if let drawable { commandBuffer.present(drawable) }
        commandBuffer.commit()
    }

    #if DEBUG
    private var lastSnapshot: Double = -100
    private var snapshotCount = 0
    private var snapshotTexture: MTLTexture?
    private var offscreenTexture: MTLTexture?

    /// Snapshot runs: render a frame into an off-screen target of the view's size (see SynthDebug).
    func drawOffscreen(width: Int, height: Int, hostTime: CFTimeInterval) {
        guard width > 0, height > 0 else { return }
        if offscreenTexture?.width != width || offscreenTexture?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            offscreenTexture = device.makeTexture(descriptor: descriptor)
        }
        guard let target = offscreenTexture else { return }
        draw(in: target, drawable: nil, hostTime: hostTime)
    }

    private func captureSnapshotIfDue(_ source: MTLTexture, commandBuffer: MTLCommandBuffer) {
        guard let interval = SynthDebug.snapshotInterval, !source.isFramebufferOnly, clock - lastSnapshot >= interval else { return }
        lastSnapshot = clock
        if snapshotTexture?.width != source.width || snapshotTexture?.height != source.height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: source.pixelFormat, width: source.width,
                                                                      height: source.height, mipmapped: false)
            descriptor.storageMode = .shared
            snapshotTexture = device.makeTexture(descriptor: descriptor)
        }
        guard let target = snapshotTexture, let blit = commandBuffer.makeBlitCommandEncoder() else { return }
        blit.copy(from: source, to: target)
        blit.endEncoding()
        snapshotCount += 1
        let index = snapshotCount
        let note = String(format: "%@ · %@ · %.1f BPM conf %.2f · %@ · energy %.2f · gpu %.2f ms · scale %.2f",
                          deck.currentVisual.name, palette.name, features.bpm, features.confidence,
                          features.isLive ? "live" : "scripted", features.energy, renderer.gpuMilliseconds, renderer.renderScale)
        commandBuffer.addCompletedHandler { _ in
            DispatchQueue.main.async { SynthDebug.writeSnapshot(target, index: index, note: note) }
        }
        // Snapshot runs step through the deck so one launch covers several visuals.
        if SynthDebug.cyclesVisuals { nextVisual() }
    }
    #endif

    func makeFrame(hostTime: CFTimeInterval) -> SynthRenderer.Frame {
        let dt = lastHostTime.map { min(max(hostTime - $0, 0), 0.1) } ?? 1.0 / 60
        lastHostTime = hostTime

        let isLive = analyzer.update(dt: dt)
        let playing = player?.timeControlStatus == .playing
        let mediaTime = player?.currentTime().seconds ?? 0
        if isLive {
            features = analyzer.features
            scripted = nil
        } else if playing, clock - itemStartClock > 2 {
            // No tappable audio: follow an internal arrangement locked to the playhead.
            let next = SynthScriptedAudio.features(at: mediaTime.isFinite ? mediaTime : clock, mode: .club, previous: scripted)
            scripted = next
            features = next
        } else {
            features = analyzer.features
        }
        features = continuousBeats(features)
        return advance(features: features, mediaTime: mediaTime.isFinite ? mediaTime : 0, dt: dt)
    }

    /// Steps the clocks, deck, history and bursts by one frame of `dt` and builds renderer input.
    /// Shared with the harness.
    func advance(features f: SynthFeatures, mediaTime: Double, dt: Double) -> SynthRenderer.Frame {
        clock += dt
        driveClock += dt * Double(0.25 + 1.5 * f.level + 0.6 * f.energy)
        bassClock += dt * Double(f.bass)
        features = f
        if deck.update(time: clock, features: f) { visualChanged() }

        // Spectrum history scrolls at a fixed rate; the phase lets shaders move between rows smoothly.
        historyPhase += dt * SynthSlots.historyRate
        var historyUpdate: [UInt8]?
        while historyPhase >= 1 {
            historyPhase -= 1
            historyCount += 1
            let bins = SynthSlots.spectrumBins
            history.withUnsafeMutableBufferPointer { buffer in
                let base = buffer.baseAddress!
                memmove(base + bins, base, (SynthSlots.historyRows - 1) * bins)
                for b in 0..<bins { base[b] = UInt8(max(0, min(1, f.spectrum[b])) * 255) }
            }
            historyDirty = true
        }
        if historyDirty {
            historyUpdate = history
            historyDirty = false
        }

        // Bursts follow kicks; without drums they keep a slow pulse of their own.
        sinceBurst += dt
        burstFired = false
        if f.kickFired || f.dropFired {
            fireBurst()
        } else if f.silence < 0.5, sinceBurst > nextIdleBurst {
            fireBurst()
            nextIdleBurst = 1.4 + 1.6 * Double(SynthRandom.fnv1a("\(Int(burstIndex))") % 1000) / 1000
        }

        let visual = deck.currentVisual
        var frame = SynthRenderer.Frame(
            current: uniforms(features: f, started: deck.started, startedBeat: deck.startedBeat, variant: deck.variant,
                              mediaTime: mediaTime, dt: dt),
            currentVisual: visual, palette: palette.colors, signal: f.spectrum + f.wave, history: historyUpdate)
        var post = visual.post
        if let transition = deck.transition {
            let progress = Float(transition.progress(at: clock))
            let from = deck.visuals[transition.from]
            frame.previous = uniforms(features: f, started: transition.fromStart, startedBeat: transition.fromStartBeat,
                                      variant: transition.fromVariant, mediaTime: mediaTime, dt: dt)
            frame.previousVisual = from
            frame.transition.a = SIMD4(progress, 0, 0, 0)
            post = SynthPostStyle(bloom: mix(from.post.bloom, post.bloom, progress), grain: mix(from.post.grain, post.grain, progress),
                                  aberration: mix(from.post.aberration, post.aberration, progress),
                                  vignette: mix(from.post.vignette, post.vignette, progress),
                                  scanlines: mix(from.post.scanlines, post.scanlines, progress))
        }
        frame.transition.b = SIMD4(f.kick, Float(clock), 0, 0)
        frame.post.a = SIMD4(post.bloom, post.grain, post.aberration * (0.4 + 0.6 * f.kick), post.vignette)
        frame.post.b = SIMD4(Float(clock.truncatingRemainder(dividingBy: 1000)), f.kick, 0.7, post.scanlines)
        let flash = reduceMotion ? 0 : max(0, f.drop - 0.9) * 1.5
        frame.post.c = SIMD4(0, 0, flash, 0)
        return frame
    }

    private func fireBurst() {
        burstIndex += 1
        sinceBurst = 0
        burstFired = true
    }

    /// Keeps the beat count moving forward across seeks and switches between live and scripted
    /// audio, so bar counting never jumps backwards or leaps ahead.
    private func continuousBeats(_ input: SynthFeatures) -> SynthFeatures {
        var f = input
        let raw = f.beatIndex
        if let last = lastRawBeat {
            let jump = raw - last
            if lastBeatWasLive != f.isLive || jump < 0 || jump > 4 {
                beatOffset = lastBeatOut - raw + (f.beatPhase < lastBeatPhase ? 1 : 0)
            }
        }
        lastRawBeat = raw
        lastBeatWasLive = f.isLive
        lastBeatPhase = f.beatPhase
        f.beatIndex = raw + beatOffset
        lastBeatOut = f.beatIndex
        return f
    }

    private func uniforms(features f: SynthFeatures, started: Double, startedBeat: Double, variant: Float,
                          mediaTime: Double, dt: Double) -> SynthUniforms {
        var u = SynthUniforms()
        // Clocks are rebased to the hour the visual started in: small enough for Float precision and
        // continuous while a visual is showing.
        func rebased(_ value: Double) -> Float { Float(value - floor(started / 3600) * 3600) }
        u.time = SIMD4(rebased(clock), Float(clock - started), Float(dt), Float(mediaTime.truncatingRemainder(dividingBy: 36_000)))
        u.audio = SIMD4(f.level, f.bass, f.mid, f.high)
        u.hits = SIMD4(f.kick, f.snare, f.hat, f.onset)
        u.beat = SIMD4(f.beatPhase, f.barPhase, Float(f.beatIndex.truncatingRemainder(dividingBy: 65_536)), f.bpm)
        u.flow = SIMD4(f.energy, f.build, f.drop, Float(bassClock.truncatingRemainder(dividingBy: 3600)))
        u.tone = SIMD4(f.brightness, f.confidence, f.flux, f.silence)
        let beats = max(0, f.beatIndex + Double(f.beatPhase) - startedBeat)
        u.misc = SIMD4(mixSeed, variant, Float(beats), Float(driveClock.truncatingRemainder(dividingBy: 3600)))
        u.hist = SIMD4(Float(historyPhase), Float(historyCount % 4096), Float(SynthSlots.historyRate),
                       Float(burstIndex.truncatingRemainder(dividingBy: 4096)))
        u.extra = SIMD4(burstFired ? 1 : 0, Float(sinceBurst), 0, 0)
        return u
    }

    // MARK: - Harness hooks

    var harnessClock: Double { clock }

    /// Jumps straight to a visual with fresh history (harness).
    func harnessShow(_ index: Int) {
        deck.autoCycle = false
        deck.select(index, time: clock, cut: true)
        visualIndex = deck.current
        renderer.clearHistory()
        history = [UInt8](repeating: 0, count: history.count)
        historyDirty = true
        burstIndex = 0
        sinceBurst = 10
    }
}

private func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
