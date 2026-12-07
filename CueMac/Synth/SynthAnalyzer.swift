//
//  SynthAnalyzer.swift
//  CueMac
//
//  Turns raw PCM into things a motion designer can animate with: a log spectrum,
//  auto-gained bass/mid/high, kick/snare/hat hits, tempo and beat phase, slow
//  energy, builds and drops. Analysis runs at a fixed 100 Hz hop so it behaves
//  the same at any display rate.
//

import Accelerate
import Foundation

nonisolated final class SynthAnalyzer {
    let ring: SynthSampleRing
    private(set) var features = SynthFeatures()

    // FFT
    private let size = 2048
    private let log2Size: vDSP_Length = 11
    private let fft: FFTSetup
    private var window: [Float]
    private var samples: [Float]
    private var windowed: [Float]
    private var real: [Float]
    private var imag: [Float]
    private var power: [Float]
    private var bandRanges: [(lo: Float, hi: Float, centre: Float)] = []
    private var bandSampleRate: Double = 0
    private var bands = [Float](repeating: 0, count: SynthSlots.spectrumBins)
    private var previousBands = [Float](repeating: 0, count: SynthSlots.spectrumBins)
    private var dbCeiling: Float = -20
    /// Slow-moving loudness references per band group (0.3 dB/s release) for absolute gates,
    /// unlike the display ceiling which follows every swell.
    private var bassRef: Float = -200, midRef: Float = -200, highRef: Float = -200

    // Timing
    private var generation = -1
    private var readHead: Double = 0
    private var processedHead: Int64 = 0
    private var lastWritten: Int64 = 0
    private var chunk: Double = 2048
    private var stalledFor: Double = 10
    private let hopRate: Double = 100
    /// Monotonic analysis clock (seconds of audio analysed), immune to seeks and rate changes.
    private var analysisTime: Double = 0
    private var itemTime: Double = 0

    // Levels
    private var bassRange = AutoRange(), midRange = AutoRange(), highRange = AutoRange(), levelRange = AutoRange()
    private var fluxRange = AutoRange(decay: 0.998)
    private var displayRanges = [AutoRange](repeating: AutoRange(low: 0.3, high: 0.6, decay: 0.999), count: SynthSlots.spectrumBins)
    private var waveRange: Float = 0.1

    // Onsets
    private var kickDetector = OnsetDetector(cooldown: 0.22, sensitivity: 1.35)
    private var snareDetector = OnsetDetector(cooldown: 0.14, sensitivity: 1.6)
    private var hatDetector = OnsetDetector(cooldown: 0.07, sensitivity: 1.5)

    // Tempo
    private var onsetHistory = [Float](repeating: 0, count: 800)   // 8 s at 100 Hz, newest last
    private var onsetMean: Float = 0
    private var hopsSinceTempo = 0
    private var bpmCandidate: Float = 0
    private var candidateVotes = 0
    private var hasLocked = false
    private var lockedEnergy: Float = 0
    private var beatClock: Double = 0
    private var phaseError: Double = 0
    private var slotStrength = [Float](repeating: 0, count: 4)
    private var barOffset = 0
    private var barOffsetVotes = 0

    // Flow
    private var energyFast: Float = 0, energySlow: Float = 0, energyLong: Float = 0
    private var bassBody: Float = 0, bassPeak: Float = 0
    private var lowEndPresent = false
    private var secondsSinceDrop: Double = 60
    /// Seconds since a detected (not grid-assisted) kick; a long gap is a breakdown.
    private var secondsSinceRealKick: Double = 0
    /// Beat clock at the last kick pulse, so a detected kick and a grid pulse never double up.
    private var lastKickBeat: Double = -10
    private var silentFor: Double = 0

    /// Drops detected so far (harness reporting).
    private(set) var drops = 0

    // Frame events
    private var pendingKick = false
    private var pendingDrop = false
    private var pendingBeats = 0

    init(ring: SynthSampleRing) {
        self.ring = ring
        fft = vDSP_create_fftsetup(log2Size, FFTRadix(kFFTRadix2))!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
        samples = [Float](repeating: 0, count: size)
        windowed = [Float](repeating: 0, count: size)
        real = [Float](repeating: 0, count: size / 2)
        imag = [Float](repeating: 0, count: size / 2)
        power = [Float](repeating: 0, count: size / 2)
    }

    deinit { vDSP_destroy_fftsetup(fft) }

    /// Advances analysis by one display frame of `dt` seconds. Returns false if no audio arrived.
    @discardableResult
    func update(dt: Double) -> Bool {
        let dt = min(max(dt, 0), 0.1)
        let state = ring.state
        let sampleRate = state.sampleRate
        let newItem = state.generation != generation
        // A burst far bigger than any tap chunk means analysis wasn't running (synth hidden, window
        // occluded, main-thread stall): resync to the writer instead of treating it as chunk size.
        let gap = Double(state.written - lastWritten) > sampleRate * 0.5
        if newItem || gap {
            generation = state.generation
            readHead = Double(state.written)
            processedHead = state.written
            lastWritten = state.written
            chunk = newItem ? 2048 : min(chunk, sampleRate * 0.1)
            previousBands = [Float](repeating: 0, count: previousBands.count)
            phaseError = 0
            if newItem {
                // New item or seek: keep the tempo (a seek rarely changes it) but re-find the grid.
                onsetHistory = [Float](repeating: 0, count: onsetHistory.count)
                hopsSinceTempo = -150
                hasLocked = false
                lockedEnergy = 0
                slotStrength = [Float](repeating: 0, count: 4)
                barOffsetVotes = 0
                secondsSinceRealKick = 0
                itemTime = 0
            }
        }

        let arrived = state.written - lastWritten
        if arrived > 0 {
            chunk = min(sampleRate * 0.25, max(Double(arrived), chunk * 0.995))
            stalledFor = 0
        } else {
            stalledFor += dt
        }
        lastWritten = state.written

        let hop = max(1, Int64((sampleRate / hopRate).rounded()))
        if stalledFor < 0.35 {
            // Pace a read head at real time about one tap chunk behind the writer, so analysis
            // advances smoothly even though the tap delivers audio in bursts.
            readHead += dt * sampleRate
            let target = Double(state.written) - chunk
            readHead += (target - readHead) * min(1, dt * 4)
            readHead = min(readHead, Double(state.written))
            if Double(state.written) - readHead > sampleRate * 0.5 { readHead = target }
            if Double(processedHead) < readHead - sampleRate * 0.5 { processedHead = Int64(readHead) - hop }

            var hops = 0
            while processedHead + hop <= Int64(readHead), hops < 12 {
                processedHead += hop
                hops += 1
                analyze(endingAt: processedHead, sampleRate: sampleRate)
            }
        } else {
            idle(dt: dt)
        }

        features.kickFired = pendingKick
        features.dropFired = pendingDrop
        features.beatsElapsed = pendingBeats
        pendingKick = false
        pendingDrop = false
        pendingBeats = 0
        features.isLive = stalledFor < 1.0
        return features.isLive
    }

    // MARK: - One 10 ms hop

    private func analyze(endingAt end: Int64, sampleRate: Double) {
        let dt: Float = Float(1 / hopRate)
        let ok = samples.withUnsafeMutableBufferPointer { ring.copy(endingAt: end, count: size, into: $0.baseAddress!) }
        guard ok else { return }
        if bandSampleRate != sampleRate { buildBands(sampleRate: sampleRate) }

        // Level from the newest 20 ms.
        var rms: Float = 0
        let recent = max(1, min(size, Int(sampleRate * 0.02)))
        samples.withUnsafeBufferPointer { buffer in
            vDSP_rmsqv(buffer.baseAddress! + (size - recent), 1, &rms, vDSP_Length(recent))
        }
        let dbfs = 20 * log10(max(rms, 1e-7))

        // Spectrum.
        vDSP.multiply(samples, window, result: &windowed)
        real.withUnsafeMutableBufferPointer { realBuffer in
            imag.withUnsafeMutableBufferPointer { imagBuffer in
                var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imagBuffer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(size / 2))
                    }
                }
                vDSP_fft_zrip(fft, &split, 1, log2Size, FFTDirection(FFT_FORWARD))
                imagBuffer[0] = 0 // Nyquist is packed here; ignore it.
                power.withUnsafeMutableBufferPointer { out in
                    vDSP_zvmags(&split, 1, out.baseAddress!, 1, vDSP_Length(size / 2))
                }
            }
        }

        var frameMax: Float = -200
        var raw = [Float](repeating: 0, count: bands.count)
        for (b, range) in bandRanges.enumerated() {
            let p = bandPower(range.lo, range.hi)
            // +3 dB/octave tilt so hats read as clearly as kicks.
            let db = 10 * log10(p + 1e-12) + 3 * log2(max(range.centre, 20) / 1000)
            raw[b] = db
            frameMax = max(frameMax, db)
        }
        dbCeiling = max(frameMax, dbCeiling - 0.04)
        let floorDB = dbCeiling - 58
        var centroidNum: Float = 0, centroidDen: Float = 0
        var lowFlux: Float = 0, midFlux: Float = 0, highFlux: Float = 0, totalFlux: Float = 0
        var bassSum: Float = 0, bassCount: Float = 0, midSum: Float = 0, midCount: Float = 0, highSum: Float = 0, highCount: Float = 0
        var bassDB: Float = 0, midDB: Float = 0, midDBCount: Float = 0, highDB: Float = 0
        for b in 0..<bands.count {
            let v = pow(max(0, min(1, (raw[b] - floorDB) / 58)), 1.4)
            let f = bandRanges[b].centre
            let rise = max(0, v - previousBands[b])
            previousBands[b] = v
            totalFlux += rise
            if f >= 35, f < 160 { lowFlux += rise; bassSum += v; bassCount += 1; bassDB += raw[b] }
            if f >= 160, f < 2_500 { midSum += v; midCount += 1; midDB += raw[b]; midDBCount += 1 }
            if (f >= 180 && f < 500) || (f >= 1_500 && f < 5_000) { midFlux += rise }
            if f >= 5_000, f < 14_000 { highFlux += rise; highSum += v; highCount += 1; highDB += raw[b] }
            centroidNum += v * Float(b)
            centroidDen += v
            // Display spectrum: partly each band against its own recent range (dense masters sit
            // uniformly high otherwise), fast attack, slower release.
            let shown = pow(0.4 * v + 0.6 * displayRanges[b].map(v), 1.25)
            let current = features.spectrum[b]
            features.spectrum[b] = current + (shown - current) * (shown > current ? 0.55 : 0.12)
            bands[b] = v
        }

        let bass = bassSum / max(bassCount, 1)
        let mid = midSum / max(midCount, 1)
        let high = highSum / max(highCount, 1)
        // Absolute band loudness against the slow reference: gates hits so a quiet, drumless passage
        // (whose relative levels are auto-gained up) doesn't fire phantom kicks.
        bassDB /= max(bassCount, 1)
        midDB /= max(midDBCount, 1)
        highDB /= max(highCount, 1)
        // Release faster when far above the music, so a much quieter next mix isn't gated for long.
        func follow(_ ref: inout Float, _ db: Float) { ref = max(db, ref - (db < ref - 24 ? 0.02 : 0.003)) }
        follow(&bassRef, bassDB)
        follow(&midRef, midDB)
        follow(&highRef, highDB)
        let bassPresence = max(0, min(1, (bassDB - (bassRef - 30)) / 30))
        features.bass = smooth(features.bass, bassRange.map(bass), attack: 0.5, release: 0.09)
        features.mid = smooth(features.mid, midRange.map(mid), attack: 0.45, release: 0.08)
        features.high = smooth(features.high, highRange.map(high), attack: 0.6, release: 0.12)
        let level = max(0, min(1, (dbfs + 60) / 54))
        features.level = smooth(features.level, levelRange.map(level), attack: 0.4, release: 0.06)
        features.brightness = smooth(features.brightness, centroidDen > 0 ? centroidNum / centroidDen / Float(bands.count - 1) : 0,
                                     attack: 0.1, release: 0.05)
        features.flux = smooth(features.flux, fluxRange.map(totalFlux), attack: 0.5, release: 0.1)

        // Hits.
        analysisTime += Double(dt)
        itemTime += Double(dt)
        let t = analysisTime
        if kickDetector.push(lowFlux / max(bassCount, 1), time: t, gate: bass > 0.12 && bassDB > bassRef - 20) {
            // With a confident grid, low-end hits between beats (offbeat basslines) are onsets, not kicks.
            let phase = beatClock - floor(beatClock)
            let offGrid = min(phase, 1 - phase) > 0.2
            if features.confidence > 0.5 && offGrid {
                features.onset = max(features.onset, 0.7)
            } else {
                // Drop: the first strong kick after a breakdown (≥ 6 s without one).
                if secondsSinceRealKick >= 6, bassPresence > 0.6, hasLocked, itemTime > 6, secondsSinceDrop > 16 {
                    features.drop = 1
                    pendingDrop = true
                    secondsSinceDrop = 0
                    drops += 1
                    synthLog.info("Drop at \(self.itemTime, format: .fixed(precision: 1))s into the item")
                }
                secondsSinceRealKick = 0
                if beatClock - lastKickBeat > 0.3 {
                    features.kick = 1
                    pendingKick = true
                    lastKickBeat = beatClock
                }
                features.onset = 1
                nudgePhaseToKick()
            }
        }
        if snareDetector.push(midFlux, time: t, gate: mid > 0.1 && midDB > midRef - 22) {
            features.snare = 1
            features.onset = 1
        }
        if hatDetector.push(highFlux / max(highCount, 1), time: t, gate: high > 0.05 && highDB > highRef - 24) {
            features.hat = 1
            features.onset = max(features.onset, 0.6)
        }
        features.kick *= exp(-dt / 0.13)
        features.snare *= exp(-dt / 0.12)
        features.hat *= exp(-dt / 0.06)
        features.onset *= exp(-dt / 0.1)

        // Tempo.
        let strength = lowFlux / max(bassCount, 1) * 1.0 + midFlux * 0.35 + highFlux / max(highCount, 1) * 0.25
        onsetMean += (strength - onsetMean) * 0.02
        onsetHistory.removeFirst()
        onsetHistory.append(max(0, strength - onsetMean))
        hopsSinceTempo += 1
        if hopsSinceTempo >= 50 {
            hopsSinceTempo = 0
            estimateTempo()
        }
        advanceBeat(seconds: Double(dt))

        // Flow: energy, builds, drops, silence.
        let absolute = max(0, min(1, (dbfs + 42) / 32))
        energyFast += (absolute - energyFast) * (dt / 1.0)
        energySlow += (absolute - energySlow) * (dt / 10)
        energyLong += (absolute * 0.6 + bass * 0.4 - energyLong) * (dt / 3)
        features.energy = max(0, min(1, energyLong))
        features.build = smooth(features.build, max(0, min(1, (energyFast - energySlow) * 5 + (features.high - features.bass) * 0.3)),
                                attack: 0.05, release: 0.05)
        // Bass body/peak gate the grid-assisted pulses (no pulses through a breakdown).
        if itemTime < 0.05 { bassBody = bassPresence; bassPeak = bassPresence }
        bassBody += (bassPresence - bassBody) * (dt / 0.5)
        bassPeak = max(bassBody, bassPeak - dt * 0.01)
        lowEndPresent = bassBody > bassPeak - 0.3
        secondsSinceDrop += Double(dt)
        secondsSinceRealKick += Double(dt)
        features.drop *= exp(-dt / 2.5)
        silentFor = dbfs < -58 ? silentFor + Double(dt) : 0
        features.silence = smooth(features.silence, silentFor > 0.4 ? 1 : 0, attack: 0.05, release: 0.2)

        // Waveform: newest 1024 samples decimated to 256, auto-scaled.
        var peak: Float = 0
        for i in 0..<SynthSlots.waveCount {
            let value = samples[size - 1024 + i * 4]
            peak = max(peak, abs(value))
            features.wave[i] = value
        }
        waveRange = max(peak, waveRange * 0.995, 0.02)
        for i in 0..<SynthSlots.waveCount { features.wave[i] /= waveRange }
    }

    /// Keeps visuals breathing while paused: envelopes decay, silence rises.
    private func idle(dt: Double) {
        let k = Float(exp(-dt / 0.25))
        features.kick *= k; features.snare *= k; features.hat *= k; features.onset *= k
        features.bass *= k; features.mid *= k; features.high *= k; features.level *= k
        features.flux *= k; features.drop *= k
        for i in 0..<features.spectrum.count { features.spectrum[i] *= k }
        for i in 0..<features.wave.count { features.wave[i] *= k }
        features.silence += (1 - features.silence) * Float(min(1, dt * 3))
    }

    // MARK: - Tempo and phase

    private func estimateTempo() {
        let n = onsetHistory.count
        let o = onsetHistory
        var r0: Float = 0
        vDSP_dotpr(o, 1, o, 1, &r0, vDSP_Length(n))
        guard r0 > 1e-6 else { features.confidence *= 0.7; return }

        func autocorr(_ lag: Int) -> Float {
            guard lag > 0, lag < n / 2 else { return 0 }
            var sum: Float = 0
            o.withUnsafeBufferPointer { p in
                vDSP_dotpr(p.baseAddress! + lag, 1, p.baseAddress!, 1, &sum, vDSP_Length(n - lag))
            }
            return sum / Float(n - lag)
        }

        let minLag = 33, maxLag = 86   // ≈ 182…70 BPM
        var scores = [Float](repeating: 0, count: maxLag + 2)
        for lag in (minLag - 1)...(maxLag + 1) {
            let bpm = Float(6000) / Float(lag)
            let prior = exp(-0.5 * pow(log2(bpm / 122) / 0.55, 2))
            scores[lag] = (autocorr(lag) + 0.5 * autocorr(lag * 2) + 0.25 * autocorr(lag * 3)) * (0.4 + 0.6 * prior)
        }
        var best = minLag
        for lag in minLag...maxLag where scores[lag] > scores[best] { best = lag }
        let window = scores[minLag...maxLag]
        let mean = window.reduce(0, +) / Float(window.count)
        let variance = window.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(window.count)
        let prominence = (scores[best] - mean) / max(sqrt(variance), 1e-6)
        let confidence = max(0, min(1, (prominence - 1.2) / 2.5)) * min(1, autocorr(best) / (r0 / Float(n)) * 2.5)

        // Parabolic peak refinement.
        let a = scores[best - 1], b = scores[best], c = scores[best + 1]
        let denom = a - 2 * b + c
        let offset = abs(denom) > 1e-9 ? 0.5 * (a - c) / denom : 0
        let bpm = Float(6000) / (Float(best) + max(-0.5, min(0.5, offset)))

        // Without onset energy there's no groove to follow (a breakdown, or beatless music): fade the
        // confidence and freeze tempo and phase instead of chasing noise.
        let energy = r0 / Float(n)
        if confidence > 0.5 { lockedEnergy = max(energy, lockedEnergy * 0.98) }
        let ratio = lockedEnergy > 0 ? energy / lockedEnergy : 1
        let gated = confidence * max(0, min(1, (ratio - 0.05) / 0.15))
        features.confidence += (gated - features.confidence) * 0.35
        guard ratio > 0.25, gated > 0.15 else { phaseError = 0; return }
        let current = features.bpm
        // Tempos related to the locked one by a simple ratio are usually the same groove heard
        // through a breakdown or a busy percussion layer; don't jump to them on thin evidence.
        let related = [0.5, 2, 2.0 / 3, 1.5, 0.75, 4.0 / 3].contains { abs(Double(bpm / current) - $0) < 0.04 }
        let votesNeeded = !hasLocked ? 1 : (related ? 6 : 3)
        if abs(bpm - current) / current < 0.035 {
            features.bpm = current + (bpm - current) * 0.25
            candidateVotes = 0
            if confidence > 0.35 { hasLocked = true }
        } else if bpmCandidate > 0, abs(bpm - bpmCandidate) / bpmCandidate < 0.035 {
            candidateVotes += 1
            if candidateVotes >= votesNeeded && confidence > (hasLocked ? 0.4 : 0.2) {
                synthLog.info("Tempo \(current, format: .fixed(precision: 1)) → \(bpm, format: .fixed(precision: 1)) BPM")
                features.bpm = bpm
                candidateVotes = 0
                hasLocked = confidence > 0.35
            }
        } else {
            bpmCandidate = bpm
            candidateVotes = 0
        }

        // Phase: which offset into the beat period collects the most onset strength.
        let period = Double(6000) / Double(features.bpm)
        var bestOffset = 0.0, bestSum: Float = -1
        let steps = Int(period.rounded())
        for k in 0..<steps {
            var sum: Float = 0
            var index = Double(n - 1 - k)
            while index >= 0 {
                sum += o[Int(index)]
                index -= period
            }
            if sum > bestSum { bestSum = sum; bestOffset = Double(k) }
        }
        // bestOffset hops ago was a beat, so the phase now should be bestOffset / period.
        var error = bestOffset / period - beatClock.truncatingRemainder(dividingBy: 1)
        if error > 0.5 { error -= 1 }
        if error < -0.5 { error += 1 }
        phaseError = features.confidence > 0.2 ? error : 0
    }

    private func advanceBeat(seconds: Double) {
        let bpm = Double(features.confidence > 0.12 ? features.bpm : 96)
        let advance = seconds * bpm / 60
        // Spread the latest phase error over the next hops; never run the clock backwards.
        let correction = max(-advance * 0.9, min(0.12, phaseError * 0.08))
        phaseError -= correction
        let before = beatClock
        beatClock += advance + correction
        let crossed = Int(floor(beatClock)) - Int(floor(before))
        if crossed > 0 {
            pendingBeats += crossed
            // On a confident grid with the low end in, every beat pulses even when a soft kick
            // slips under the detector (a detected kick within 0.3 beat stands in for it).
            if features.confidence > 0.6, lowEndPresent, beatClock - lastKickBeat > 0.3 {
                features.kick = max(features.kick, 0.85)
                pendingKick = true
                lastKickBeat = floor(beatClock)
            }
            // Downbeat estimate: the beat slot collecting the most low-end accumulates votes.
            let slot = Int(floor(beatClock)) & 3
            for i in 0..<4 { slotStrength[i] *= 0.97 }
            slotStrength[slot] += features.bass + features.kick
            let strongest = slotStrength.indices.max { slotStrength[$0] < slotStrength[$1] } ?? 0
            if strongest != barOffset {
                barOffsetVotes += 1
                if barOffsetVotes > 24 { barOffset = strongest; barOffsetVotes = 0 }
            } else {
                barOffsetVotes = 0
            }
        }
        features.beatIndex = floor(beatClock)
        features.beatPhase = Float(beatClock - floor(beatClock))
        let inBar = Double((Int(floor(beatClock)) - barOffset) & 3)
        features.barPhase = Float((inBar + Double(features.beatPhase)) / 4)
    }

    private func nudgePhaseToKick() {
        guard features.confidence > 0.3 else { return }
        var error = -beatClock.truncatingRemainder(dividingBy: 1)
        if error < -0.5 { error += 1 }
        if abs(error) < 0.18 { beatClock += max(0, error * 0.25) }
    }

    // MARK: - Helpers

    private func buildBands(sampleRate: Double) {
        bandSampleRate = sampleRate
        let lo = 30.0, hi = min(16_000.0, sampleRate * 0.47)
        let binHz = sampleRate / Double(size)
        bandRanges = (0..<SynthSlots.spectrumBins).map { b in
            let f0 = lo * pow(hi / lo, Double(b) / Double(SynthSlots.spectrumBins))
            let f1 = lo * pow(hi / lo, Double(b + 1) / Double(SynthSlots.spectrumBins))
            return (Float(f0 / binHz), Float(f1 / binHz), Float(sqrt(f0 * f1)))
        }
    }

    /// Mean power across a fractional bin range, interpolating when the band is narrower than a bin.
    private func bandPower(_ lo: Float, _ hi: Float) -> Float {
        let count = power.count
        if hi - lo < 1 {
            let centre = (lo + hi) / 2
            let i = min(max(Int(centre), 0), count - 2)
            let f = centre - Float(i)
            return power[i] * (1 - f) + power[i + 1] * f
        }
        let a = max(1, Int(lo)), b = min(count - 1, Int(ceil(hi)))
        guard b > a else { return power[a] }
        var sum: Float = 0
        for i in a..<b { sum += power[i] }
        return sum / Float(b - a)
    }

    private func smooth(_ current: Float, _ target: Float, attack: Float, release: Float) -> Float {
        current + (target - current) * (target > current ? attack : release)
    }
}

/// Maps a signal onto 0…1 against its own recent floor and peak (automatic gain).
private nonisolated struct AutoRange {
    var low: Float = 0.2
    var high: Float = 0.4
    var decay: Float = 0.9985

    mutating func map(_ x: Float) -> Float {
        high = max(x, high * decay + low * (1 - decay))
        low = min(x, low + (high - low) * 0.0008)
        let span = max(high - low, 0.08)
        return max(0, min(1, (x - low) / span))
    }
}

/// Spectral-flux peak picking against an adaptive mean + k·σ threshold.
private nonisolated struct OnsetDetector {
    var cooldown: Double
    var sensitivity: Float
    private var history = [Float](repeating: 0, count: 40)
    private var index = 0
    private var lastFire: Double = -10
    private var previous: Float = 0

    init(cooldown: Double, sensitivity: Float) {
        self.cooldown = cooldown
        self.sensitivity = sensitivity
    }

    mutating func push(_ value: Float, time: Double, gate: Bool) -> Bool {
        let mean = history.reduce(0, +) / Float(history.count)
        let variance = history.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(history.count)
        let threshold = mean + sensitivity * sqrt(variance) + 0.008
        history[index] = value
        index = (index + 1) % history.count
        defer { previous = value }
        guard gate, value > threshold, value >= previous, time - lastFire >= cooldown else { return false }
        lastFire = time
        return true
    }
}
