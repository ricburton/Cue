//
//  AudioFileService.swift
//  Cue
//
//  Service for importing, managing, and persisting audio files
//

import Foundation
import Combine
import CryptoKit
import AVFoundation
import UIKit
import UniformTypeIdentifiers

@MainActor
class AudioFileService: ObservableObject {
    static let shared = AudioFileService()

    @Published var audioFiles: [AudioFile] = []
    @Published var isLoading = false
    @Published var importError: String?

    private let storageKey = "savedAudioFiles"
    private var activeImports = 0

    // Supported audio types
    static let supportedTypes: [UTType] = [
        .audio,
        .mp3,
        .mpeg4Audio,
        .wav,
        .aiff,
        UTType(filenameExtension: "flac") ?? .audio,
        UTType(filenameExtension: "m4a") ?? .audio,
        UTType(filenameExtension: "ogg") ?? .audio
    ]

    private let importStaging = URL.temporaryDirectory.appendingPathComponent("CueAudioImports", isDirectory: true)

    private init() {
        // Only unfinished imports can survive from an earlier process in this directory.
        try? FileManager.default.removeItem(at: importStaging)
        loadSavedFiles()
    }

    // MARK: - Persistence

    private var indexURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("CueImportedAudio.json")
    }
    private var catalogError: Error?

    private func loadSavedFiles() {
        do {
            let data: Data?
            if FileManager.default.fileExists(atPath: indexURL.path) {
                data = try Data(contentsOf: indexURL)
            } else {
                data = UserDefaults.standard.data(forKey: storageKey)
            }
            if let data { audioFiles = try JSONDecoder().decode([AudioFile].self, from: data) }
        } catch {
            catalogError = error
            importError = "Couldn’t open your audio library. \(error.localizedDescription)"
        }
    }

    private func saveFiles(_ files: [AudioFile]) throws {
        if let catalogError { throw catalogError }
        try FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(files)
        try data.write(to: indexURL, options: .atomic)
        audioFiles = files
        UserDefaults.standard.removeObject(forKey: storageKey)
    }

    // MARK: - Import

    func importFile(from url: URL, sourceType: AudioSourceType = .files) async {
        activeImports += 1
        isLoading = true
        importError = nil
        defer {
            activeImports -= 1
            isLoading = activeImports > 0
        }

        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        let directory = AudioFile.directory
        let filename = UUID().uuidString + "." + url.pathExtension
        let destination = directory.appendingPathComponent(filename)
        let staged = importStaging.appendingPathComponent(filename)
        var keepCopy = false
        defer {
            try? FileManager.default.removeItem(at: staged)
            if !keepCopy { try? FileManager.default.removeItem(at: destination) }
        }

        do {
            let digest = try await Task.detached(priority: .utility) {
                try Self.copyForOfflinePlayback(from: url, to: staged)
            }.value
            let metadata = try await extractMetadata(from: staged, fallbackTitle: url.deletingPathExtension().lastPathComponent)
            guard metadata.duration.isFinite, metadata.duration > 0 else {
                importError = "Cue couldn’t read the duration of “\(url.lastPathComponent)”."
                return
            }

            // Check after the asynchronous work so concurrent imports cannot insert the same bytes twice.
            let legacy = audioFiles.first { $0.managedFilename == nil && $0.fileURL == url }
            if audioFiles.contains(where: { $0.contentDigest == digest || ($0.managedFilename != nil && $0.fileURL == url) }) {
                importError = "“\(url.lastPathComponent)” is already in Audio."
                return
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: staged, to: destination)
            guard var file = AudioFile.create(from: destination, title: metadata.title, artist: metadata.artist,
                                              duration: metadata.duration, artworkData: metadata.artworkData,
                                              sourceType: legacy?.sourceType ?? sourceType, id: legacy?.id ?? UUID().uuidString,
                                              importedAt: legacy?.importedAt ?? Date()) else {
                throw CocoaError(.fileWriteUnknown)
            }
            file.managedFilename = filename
            file.contentDigest = digest
            if let legacy {
                try saveFiles(audioFiles.map { $0.id == legacy.id ? file : $0 })
                AudioPlaybackController.shared.refreshImportedFile(file)
            } else {
                try saveFiles([file] + audioFiles)
            }
            keepCopy = true
        } catch {
            importError = "Couldn’t import “\(url.lastPathComponent)”. \(error.localizedDescription)"
        }
    }

    nonisolated private static func copyForOfflinePlayback(from source: URL, to destination: URL) throws -> String {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        var coordinationError: NSError?
        var result: Result<String, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { readableURL in
            result = Result {
                let input = try FileHandle(forReadingFrom: readableURL)
                defer { try? input.close() }
                guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let output = try FileHandle(forWritingTo: destination)
                defer { try? output.close() }
                var hash = SHA256()
                while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                    try output.write(contentsOf: chunk)
                    hash.update(data: chunk)
                }
                try output.synchronize()
                return hash.finalize().map { String(format: "%02x", $0) }.joined()
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    func removeFile(_ file: AudioFile) {
        do { try saveFiles(audioFiles.filter { $0.id != file.id }) }
        catch { importError = error.localizedDescription; return }
        AudioPlaybackController.shared.removeFromQueue(file)
        if let url = file.fileURL, url.deletingLastPathComponent().standardizedFileURL == AudioFile.directory.standardizedFileURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func removeFile(at offsets: IndexSet) {
        let files = offsets.map { audioFiles[$0] }
        files.forEach(removeFile)
    }

    // MARK: - Metadata Extraction

    private struct AudioMetadata {
        let title: String
        let artist: String?
        let duration: TimeInterval
        let artworkData: Data?
    }

    private func extractMetadata(from url: URL, fallbackTitle: String) async throws -> AudioMetadata {
        let asset = AVURLAsset(url: url)

        // Load duration
        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)

        // Load metadata
        let metadata = (try? await asset.load(.commonMetadata)) ?? []

        var title = fallbackTitle
        var artist: String?
        var artworkData: Data?

        for item in metadata {
            guard let key = item.commonKey else { continue }

            switch key {
            case .commonKeyTitle:
                if let value = try? await item.load(.stringValue) {
                    title = value
                }
            case .commonKeyArtist:
                if let value = try? await item.load(.stringValue) {
                    artist = value
                }
            case .commonKeyArtwork:
                if let value = try? await item.load(.dataValue) {
                    if let image = UIImage(data: value), let thumbnail = await image.byPreparingThumbnail(ofSize: CGSize(width: 600, height: 600)) {
                        artworkData = thumbnail.jpegData(compressionQuality: 0.85)
                    }
                }
            default:
                break
            }
        }

        return AudioMetadata(
            title: title,
            artist: artist,
            duration: durationSeconds,
            artworkData: artworkData
        )
    }

    // MARK: - URL Resolution

    func resolveURL(for file: AudioFile) -> URL? {
        file.fileURL
    }

    func files(minDuration: TimeInterval) -> [AudioFile] {
        audioFiles.filter { $0.duration >= minDuration }
    }
}

// MARK: - Document Picker Coordinator

class AudioDocumentPickerCoordinator: NSObject, UIDocumentPickerDelegate {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
        self.onPick = onPick
        self.onCancel = onCancel
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        onPick(url)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        onCancel()
    }
}

// MARK: - SwiftUI Document Picker

import SwiftUI

struct AudioDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: AudioFileService.supportedTypes)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> AudioDocumentPickerCoordinator {
        AudioDocumentPickerCoordinator(onPick: onPick, onCancel: onCancel)
    }
}
