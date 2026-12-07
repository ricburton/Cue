//
//  AudioFileService.swift
//  Cue
//
//  Service for importing, managing, and persisting audio files
//

import Foundation
import Combine
import AVFoundation
import UIKit
import UniformTypeIdentifiers

@MainActor
class AudioFileService: ObservableObject {
    static let shared = AudioFileService()

    @Published var audioFiles: [AudioFile] = []
    @Published var isLoading = false
    @Published var importError: String?

    private var catalogSubscription: AnyCancellable?
    private let storageKey = "savedAudioFiles"
    private let minimumDuration: TimeInterval = 3600 // 1 hour

    // Persistent audio files directory
    private var audioFilesDirectory: URL {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let audioDir = documentsPath.appendingPathComponent("ImportedAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        return audioDir
    }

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

    private init() {
        loadSavedFiles()
        catalogSubscription = MediaCatalogStore.shared.$items.sink { [weak self] items in
            guard let self else { return }
            self.audioFiles = self.audioFiles.filter { $0.catalogItem == nil } + items.filter { $0.kind == .audio }.map(\.audioFile)
        }
    }

    // MARK: - Persistence

    private func loadSavedFiles() {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else {
            print("AudioFileService: No saved files found")
            return
        }

        do {
            let files = try JSONDecoder().decode([AudioFile].self, from: data)
            // Unavailable imports stay in the library. A temporarily locked or
            // disconnected source must not be erased by a later catalog/import save.
            audioFiles = files
            print("AudioFileService: Loaded \(audioFiles.count) files")
        } catch {
            print("AudioFileService: Failed to decode saved files: \(error)")
        }
    }

    private func saveFiles() {
        do {
            let data = try JSONEncoder().encode(audioFiles.filter { $0.catalogItem == nil })
            UserDefaults.standard.set(data, forKey: storageKey)
            print("AudioFileService: Saved \(audioFiles.count) files")
        } catch {
            print("AudioFileService: Failed to save files: \(error)")
        }
    }

    // MARK: - Import

    func importFile(from url: URL, sourceType: AudioSourceType = .files) async {
        isLoading = true
        importError = nil

        // Start accessing security-scoped resource
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            // Extract metadata
            let metadata = try await extractMetadata(from: url)

            // Check minimum duration
            guard metadata.duration >= minimumDuration else {
                importError = "Audio file must be at least 1 hour long (\(formatDuration(metadata.duration)) is too short)"
                isLoading = false
                return
            }

            // Check for duplicates
            let fileName = url.lastPathComponent
            if audioFiles.contains(where: { $0.title == metadata.title || $0.fileURL?.lastPathComponent == fileName }) {
                importError = "This file has already been imported"
                isLoading = false
                return
            }

            // For cloud files (Dropbox, Google Drive), copy to persistent storage
            // This is necessary because temp files get deleted
            let finalURL: URL
            let finalSourceType: AudioSourceType

            if sourceType == .dropbox || sourceType == .googleDrive || url.path.contains("/tmp/") {
                // Copy to our persistent directory
                let destinationURL = audioFilesDirectory.appendingPathComponent(fileName)

                // Remove existing file if any
                try? FileManager.default.removeItem(at: destinationURL)

                // Copy the file
                try FileManager.default.copyItem(at: url, to: destinationURL)
                finalURL = destinationURL
                finalSourceType = sourceType == .files ? .local : sourceType
                print("AudioFileService: Copied cloud file to \(destinationURL)")
            } else {
                finalURL = url
                finalSourceType = sourceType
            }

            // Create AudioFile with bookmark
            guard let audioFile = AudioFile.create(
                from: finalURL,
                title: metadata.title,
                artist: metadata.artist,
                duration: metadata.duration,
                artworkData: metadata.artworkData,
                sourceType: finalSourceType
            ) else {
                importError = "Failed to create bookmark for file"
                isLoading = false
                return
            }

            // Add to collection
            audioFiles.append(audioFile)
            audioFiles.sort { $0.importedAt > $1.importedAt }
            saveFiles()

            print("AudioFileService: Imported '\(audioFile.title)' (\(audioFile.formattedDuration))")

        } catch {
            importError = "Failed to import file: \(error.localizedDescription)"
            print("AudioFileService: Import error: \(error)")
        }

        isLoading = false
    }

    func removeFile(_ file: AudioFile) {
        audioFiles.removeAll { $0.id == file.id }
        saveFiles()
        print("AudioFileService: Removed '\(file.title)'")
    }

    func removeFile(at offsets: IndexSet) {
        audioFiles.remove(atOffsets: offsets)
        saveFiles()
    }

    // MARK: - Metadata Extraction

    private struct AudioMetadata {
        let title: String
        let artist: String?
        let duration: TimeInterval
        let artworkData: Data?
    }

    private func extractMetadata(from url: URL) async throws -> AudioMetadata {
        let asset = AVURLAsset(url: url)

        // Load duration
        let duration = try await asset.load(.duration)
        let durationSeconds = CMTimeGetSeconds(duration)

        // Load metadata
        let metadata = try await asset.load(.commonMetadata)

        var title = url.deletingPathExtension().lastPathComponent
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
                    artworkData = value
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
        if let item = file.catalogItem { return CatalogMediaTransfer.shared.localURL(for: item) ?? item.url }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: file.fileBookmarkData,
            options: .withoutUI,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            print("AudioFileService: Failed to resolve URL for \(file.title)")
            return nil
        }

        if isStale {
            print("AudioFileService: Bookmark is stale for \(file.title)")
            // Could attempt to refresh bookmark here
        }

        return url
    }

    func startAccessing(_ file: AudioFile) -> Bool {
        guard let url = resolveURL(for: file) else { return false }
        return url.startAccessingSecurityScopedResource()
    }

    func stopAccessing(_ file: AudioFile) {
        guard let url = resolveURL(for: file) else { return }
        url.stopAccessingSecurityScopedResource()
    }

    // MARK: - Helpers

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        if minutes >= 60 {
            let hours = minutes / 60
            let mins = minutes % 60
            return "\(hours)h \(mins)m"
        }
        return "\(minutes)m"
    }

    // MARK: - Filtering

    var longMixes: [AudioFile] {
        audioFiles.filter { $0.duration >= minimumDuration }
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
