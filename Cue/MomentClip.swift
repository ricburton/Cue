//
//  MomentClip.swift
//  Cue
//
//  Share a moment as sound: 30 seconds of the mix (from 5 s before the heart) exported as an
//  .m4a from the file saved on the device. The export only runs when a share target is
//  picked (Transferable), so offering "Share Clip" costs nothing. Shared by both apps.
//

import AVFoundation
import CoreTransferable
import OSLog
import UniformTypeIdentifiers

nonisolated private let clipLog = Logger(subsystem: "Cue", category: "MomentClip")

nonisolated struct MomentClip: Transferable, Sendable {
    let source: URL
    let timestamp: TimeInterval
    let title: String
    /// Moment name or mix title, for the file name.
    let label: String

    static let length: TimeInterval = 30
    static let leadIn: TimeInterval = 5

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .mpeg4Audio) { clip in
            SentTransferredFile(try await clip.export())
        }
    }

    enum ClipError: Error { case exportUnavailable, exportFailed }

    /// Clips are handed to the share target (which copies them); anything a day old goes.
    private static func removeOldClips(in root: URL) {
        let cutoff = Date().addingTimeInterval(-86_400)
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for folder in folders where ((try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) < cutoff {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Exports the clip to a temporary .m4a and returns its URL.
    @concurrent func export() async throws -> URL {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        let start = max(0, min(timestamp - Self.leadIn, duration - Self.length))
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw ClipError.exportUnavailable
        }
        session.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                        duration: CMTime(seconds: min(Self.length, duration), preferredTimescale: 600))
        let metadata = AVMutableMetadataItem()
        metadata.identifier = .commonIdentifierTitle
        metadata.value = (label == title ? title : "\(label) (\(title))") as NSString
        session.metadata = [metadata]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MomentClips", isDirectory: true)
        Self.removeOldClips(in: root)
        // A folder per export: two shares of one moment at once can't collide.
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let total = Int(timestamp)
        let time = total >= 3_600 ? String(format: "%dh%02dm%02ds", total / 3_600, total % 3_600 / 60, total % 60)
                                  : String(format: "%dm%02ds", total / 60, total % 60)
        let cleaned = label.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>")).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        let safe = cleaned.isEmpty ? "Moment" : cleaned
        let output = directory.appendingPathComponent("\(safe.prefix(60)) \(time).m4a")
        try? FileManager.default.removeItem(at: output)
        try await session.export(to: output, as: .m4a)
        clipLog.info("Exported clip at \(timestamp, format: .fixed(precision: 0)) s")
        return output
    }
}
