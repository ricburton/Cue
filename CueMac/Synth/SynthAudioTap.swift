//
//  SynthAudioTap.swift
//  CueMac
//
//  Captures the playing mix's PCM with an MTAudioProcessingTap on the AVPlayerItem
//  and keeps the most recent mono samples in a ring the analyzer reads each frame.
//

import AVFoundation
import MediaToolbox
import os

/// Mono sample history written on the audio render thread and read on the main thread.
nonisolated final class SynthSampleRing: @unchecked Sendable {
    static let capacity = 1 << 17   // ≈ 2.7 s at 48 kHz
    private static let mask = Int64(capacity - 1)

    private let storage: UnsafeMutablePointer<Float>
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var written: Int64 = 0
    private var sampleRate: Double = 44_100
    private var generation = 0
    // Processing format, set in the tap's prepare callback.
    private var channels = 2
    private var interleaved = false
    private var isFloat = true

    init() {
        storage = .allocate(capacity: Self.capacity)
        storage.initialize(repeating: 0, count: Self.capacity)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        storage.deallocate()
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    struct State {
        var written: Int64
        var sampleRate: Double
        var generation: Int
    }

    var state: State {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return State(written: written, sampleRate: sampleRate, generation: generation)
    }

    func prepare(format: AudioStreamBasicDescription) {
        os_unfair_lock_lock(lock)
        sampleRate = format.mSampleRate > 0 ? format.mSampleRate : 44_100
        channels = max(1, Int(format.mChannelsPerFrame))
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        generation += 1
        os_unfair_lock_unlock(lock)
    }

    /// Marks a discontinuity (new item, seek) so the analyzer can resync.
    func bumpGeneration() {
        os_unfair_lock_lock(lock)
        generation += 1
        os_unfair_lock_unlock(lock)
    }

    /// Called from the tap's process callback with the source audio.
    func write(_ bufferList: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard frames > 0 else { return }
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        guard isFloat else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        guard let first = buffers.first, let firstData = first.mData else { return }
        let start = written
        if interleaved || buffers.count == 1 {
            let perFrame = max(1, Int(first.mNumberChannels))
            let samples = firstData.assumingMemoryBound(to: Float.self)
            let count = min(frames, Int(first.mDataByteSize) / (MemoryLayout<Float>.size * perFrame))
            for i in 0..<count {
                var sum: Float = 0
                for c in 0..<min(perFrame, 2) { sum += samples[i * perFrame + c] }
                storage[Int((start + Int64(i)) & Self.mask)] = sum / Float(min(perFrame, 2))
            }
            written += Int64(count)
        } else {
            let left = firstData.assumingMemoryBound(to: Float.self)
            let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) ?? left
            let count = min(frames, Int(first.mDataByteSize) / MemoryLayout<Float>.size)
            for i in 0..<count {
                storage[Int((start + Int64(i)) & Self.mask)] = (left[i] + right[i]) * 0.5
            }
            written += Int64(count)
        }
    }

    /// Harness path: append mono samples directly.
    func write(mono samples: UnsafeBufferPointer<Float>, sampleRate rate: Double) {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        sampleRate = rate
        for (i, value) in samples.enumerated() {
            storage[Int((written + Int64(i)) & Self.mask)] = value
        }
        written += Int64(samples.count)
    }

    /// Copies `count` samples ending at absolute sample `end`. False if they're no longer (or not yet) held.
    func copy(endingAt end: Int64, count: Int, into destination: UnsafeMutablePointer<Float>) -> Bool {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        let begin = end - Int64(count)
        guard begin >= 0, end <= written, written - begin <= Int64(Self.capacity) else { return false }
        for i in 0..<count {
            destination[i] = storage[Int((begin + Int64(i)) & Self.mask)]
        }
        return true
    }
}

/// Installs the processing tap on player items. Tap callbacks run on the audio thread.
nonisolated enum SynthAudioTap {
    /// Attaches a pre-effects tap (so muting doesn't starve the visuals) feeding `ring`, and returns
    /// the audio mix it installed on the item (so the caller can remove exactly that later).
    static func attach(to item: AVPlayerItem, ring: SynthSampleRing) async -> AVAudioMix? {
        let tracks: [AVAssetTrack]
        do {
            tracks = try await item.asset.loadTracks(withMediaType: .audio)
        } catch {
            synthLog.error("Audio tracks failed to load: \(error.localizedDescription)")
            return nil
        }
        guard let track = tracks.first else {
            synthLog.info("Mix has no audio track; the synth will use its internal clock")
            return nil
        }

        let retained = Unmanaged.passRetained(ring)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: retained.toOpaque(),
            init: { _, clientInfo, storageOut in
                storageOut.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<SynthSampleRing>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                Unmanaged<SynthSampleRing>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().prepare(format: format.pointee)
            },
            unprepare: nil,
            process: { tap, frameCount, _, bufferList, framesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(tap, frameCount, bufferList, flagsOut, nil, framesOut)
                guard status == noErr else { return }
                Unmanaged<SynthSampleRing>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().write(bufferList, frames: Int(framesOut.pointee))
            })

        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                                kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        guard status == noErr, let tap else {
            retained.release()
            synthLog.error("MTAudioProcessingTapCreate failed: \(status)")
            return nil
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        await MainActor.run { item.audioMix = mix }
        ring.bumpGeneration()
        synthLog.info("Audio tap attached")
        return mix
    }
}
