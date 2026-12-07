//
//  TrackIdentifier.swift
//  Cue
//
//  "What's this track?" for DJ sets: ShazamKit matches 10 seconds of the mix read straight
//  from the local file at the playhead (no microphone, nothing downloaded). Needs the
//  ShazamKit App Service enabled for the app's identifier in the developer portal; without
//  it every match fails with ShazamCore error 102 and the UI says the service is off.
//  Shared by the iPhone and Mac apps.
//

import AVFoundation
import OSLog
import ShazamKit

nonisolated private let trackLog = Logger(subsystem: "Cue", category: "TrackID")

/// What a player shows while identifying: listening, the match (at a time in the mix), or why not.
enum TrackIDState: Equatable {
    case listening
    case found(TrackIdentifier.Match, at: TimeInterval)
    case message(String)
}

nonisolated enum TrackIdentifier {
    struct Match: Sendable, Equatable {
        let title: String
        let artist: String?
        let appleMusicURL: URL?
        let artworkURL: URL?
    }

    enum Outcome: Sendable, Equatable {
        case match(Match)
        case noMatch
        /// ShazamKit isn't enabled for this app identifier (developer portal).
        case serviceUnavailable
        /// Not a local file, no audio, or the match request failed.
        case failed(String)
    }

    /// Identifies the music around `time` in a local file. Listens a few seconds either side
    /// so a moment saved right on a transition still has the new track in it.
    @concurrent static func identify(url: URL, at time: TimeInterval) async -> Outcome {
        guard url.isFileURL else { return .failed("Only mixes saved on this device can be identified.") }
        let signature: SHSignature
        do {
            signature = try await makeSignature(url: url, start: max(0, time - 2), duration: 10)
        } catch {
            trackLog.error("Signature failed: \(error.localizedDescription, privacy: .public)")
            return .failed("Couldn't read the audio here.")
        }
        trackLog.info("Signature: \(signature.duration, format: .fixed(precision: 1)) s from \(time, format: .fixed(precision: 0)) s")
        switch await SHSession().result(from: signature) {
        case .match(let match):
            guard let item = match.mediaItems.first, let title = item.title else { return .noMatch }
            trackLog.info("Matched \(title, privacy: .public) at \(time, format: .fixed(precision: 0)) s")
            return .match(Match(title: title, artist: item.artist, appleMusicURL: item.appleMusicURL, artworkURL: item.artworkURL))
        case .noMatch:
            return .noMatch
        case .error(let error, _):
            let nsError = error as NSError
            trackLog.error("Match failed: \(nsError.domain, privacy: .public) \(nsError.code) (\(String(describing: nsError.userInfo[NSUnderlyingErrorKey]), privacy: .public))")
            if isServiceDisabled(nsError) { return .serviceUnavailable }
            return .failed("Couldn't reach Shazam. Check your connection and try again.")
        }
    }

    /// ShazamCore 102, or a 401 from the Shazam API, anywhere in the error chain (iOS wraps it
    /// in ShazamKit 202 "match attempt failed"; macOS returns it directly).
    private static func isServiceDisabled(_ error: NSError) -> Bool {
        var current: NSError? = error
        while let error = current {
            if error.domain == "com.apple.ShazamCore", error.code == 102 { return true }
            if error.domain == "AMSErrorDomain", (error.userInfo["AMSStatusCode"] as? Int) == 401 { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    @concurrent private static func makeSignature(url: URL, start: TimeInterval, duration: TimeInterval) async throws -> SHSignature {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw CocoaError(.fileReadCorruptFile) }
        // Near the end of a mix, listen to the last `duration` seconds instead.
        let total = try await asset.load(.duration).seconds
        let start = total.isFinite && total > duration ? min(start, total - duration - 0.5) : 0
        let reader = try AVAssetReader(asset: asset)
        let sampleRate = 44_100.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
        ])
        guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: duration, preferredTimescale: 600))
        guard reader.startReading(),
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
        else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        let generator = SHSignatureGenerator()
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let frames = AVAudioFrameCount(length / 4)
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  let channel = buffer.floatChannelData?[0] else { continue }
            buffer.frameLength = frames
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: Int(frames) * 4, destination: channel) == kCMBlockBufferNoErr
            else { continue }
            try generator.append(buffer, at: nil)
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        reader.cancelReading()
        let signature = generator.signature()
        // ShazamKit needs at least 3 s; less means the audio couldn't be read here.
        guard signature.duration >= 3 else { throw CocoaError(.fileReadCorruptFile) }
        return signature
    }
}

#if os(iOS)
import SwiftUI

/// Track ID result in the iPhone players.
struct TrackIDBanner: View {
    let state: TrackIDState
    let onSave: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            switch state {
            case .listening:
                ProgressView().tint(.white)
                Text("Listening…").font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
            case .found(let match, _):
                AsyncImage(url: match.artworkURL) { image in image.resizable().scaledToFill() } placeholder: {
                    Image(systemName: "music.note").frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.1))
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(match.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    if let artist = match.artist { Text(artist).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
                    if let url = match.appleMusicURL {
                        Link("Open in Apple Music", destination: url).font(.caption.weight(.semibold))
                    }
                }
                Spacer(minLength: 0)
                Button(action: onSave) {
                    Image(systemName: "heart.fill").font(.system(size: 16, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(.pink))
                }
                .accessibilityLabel("Save as a named moment")
            case .message(let text):
                Image(systemName: "shazam.logo")
                Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            // Always offered, also while listening (cancels).
            Button(action: onDismiss) { Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.6)) }
                .accessibilityLabel("Dismiss")
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
}
#endif
