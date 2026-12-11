//
//  LocalAudioBrowserView.swift
//  Cue
//
//  Custom browser for local audio files with duration filtering
//  Uses document picker to access files, then filters by duration
//

import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct LocalAudioFile: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    let size: Int64
    var duration: TimeInterval?
    var isLoading: Bool = false

    var formattedSize: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }

    var formattedDuration: String? {
        guard let duration else { return nil }
        if duration < 60 { return "\(Int(duration))s" }
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m"
    }

    var meetsMinimumDuration: Bool {
        guard let duration = duration else { return false }
        return duration >= 3600 // 1 hour
    }
}

struct LocalAudioBrowserView: View {
    let onImport: ([URL]) -> Void
    let onDismiss: () -> Void

    @StateObject private var audioService = AudioFileService.shared
    @State private var files: [LocalAudioFile] = []
    @State private var isLoading = false
    @State private var selectedFileIDs: Set<UUID> = []
    @State private var showOnlyLongFiles = false
    @State private var searchText = ""
    @State private var showDocumentPicker = false


    // Check if a file is already imported to Cue
    private func isAlreadyImported(_ file: LocalAudioFile) -> Bool {
        audioService.audioFiles.contains { existingFile in
            existingFile.fileURL == file.url
        }
    }

    var filteredFiles: [LocalAudioFile] {
        var result = files

        // Filter by duration if enabled
        if showOnlyLongFiles {
            result = result.filter { $0.meetsMinimumDuration }
        }

        // Filter by search text
        if !searchText.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }

        // Sort by size (largest first)
        return result.sorted { $0.size > $1.size }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if files.isEmpty && !isLoading {
                    // Empty state - prompt to select files
                    selectFilesView
                } else {
                    // Filter toggle
                    filterHeader

                    if isLoading {
                        loadingView
                    } else {
                        fileListView
                    }
                }
            }
            .navigationTitle("Local Audio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        onDismiss()
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 16) {
                        // Add more files button (when files already selected)
                        if !files.isEmpty {
                            Button {
                                showDocumentPicker = true
                            } label: {
                                Image(systemName: "plus")
                            }
                        }

                        if !selectedFileIDs.isEmpty {
                            Button {
                                let selectedURLs = files
                                    .filter { selectedFileIDs.contains($0.id) }
                                    .map { $0.url }

                                onImport(selectedURLs)
                            } label: {
                                Text("Import (\(selectedFileIDs.count))")
                                    .fontWeight(.semibold)
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search files")
            .sheet(isPresented: $showDocumentPicker) {
                DocumentPickerView(
                    contentTypes: AudioFileService.supportedTypes,
                    allowsMultipleSelection: true
                ) { urls in
                    Task {
                        await processSelectedFiles(urls)
                    }
                }
            }
        }
    }

    // MARK: - Views

    private var selectFilesView: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: "folder.badge.plus")
                .font(.system(size: 60))
                .foregroundStyle(Color.accentColor)

            Text("Select Audio Files")
                .font(.title2)
                .fontWeight(.semibold)

            Text("Select songs or mixes from Files, including iCloud Drive. Cue saves a copy for offline playback.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Button {
                showDocumentPicker = true
            } label: {
                HStack {
                    Image(systemName: "folder")
                    Text("Browse Files")
                }
                .font(.headline)
                .foregroundStyle(.black)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(Color.accentColor)
                .cornerRadius(25)
            }

            Spacer()
        }
        .padding()
    }

    private var filterHeader: some View {
        HStack {
            Toggle("Over 1 hour only", isOn: $showOnlyLongFiles)
                .font(.subheadline)

            Spacer()

            Text("\(filteredFiles.count) files")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Color(.systemGroupedBackground))
    }

    private var loadingView: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView()
                .scaleEffect(1.5)
            Text("Analyzing audio files...")
                .font(.headline)
            Text("Checking durations")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer()
        }
    }

    private var fileListView: some View {
        List(filteredFiles) { file in
            let alreadyImported = isAlreadyImported(file)
            Button {
                if !alreadyImported {
                    if selectedFileIDs.contains(file.id) {
                        selectedFileIDs.remove(file.id)
                    } else {
                        selectedFileIDs.insert(file.id)
                    }
                }
            } label: {
                fileRow(file, isSelected: selectedFileIDs.contains(file.id), alreadyImported: alreadyImported)
            }
            .disabled(alreadyImported)
        }
        .listStyle(.plain)
    }

    private func fileRow(_ file: LocalAudioFile, isSelected: Bool = false, alreadyImported: Bool = false) -> some View {
        HStack(spacing: 12) {
            // Selection indicator
            if !alreadyImported {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }

            // Icon
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.secondary.opacity(0.12))
                    .frame(width: 44, height: 44)

                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(file.name)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    // Size
                    Text(file.formattedSize)
                        .font(.caption)
                        .foregroundColor(.secondary)

                    // Duration
                    if file.isLoading {
                        ProgressView()
                            .scaleEffect(0.6)
                    } else if let duration = file.formattedDuration {
                        Text(duration).font(.caption).foregroundStyle(.secondary)
                    }

                    // Already imported indicator
                    if alreadyImported {
                        HStack(spacing: 2) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.caption2)
                            Text("In Cue")
                        }
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }

            Spacer()

        }
        .contentShape(Rectangle())
        .opacity(alreadyImported ? 0.5 : 1)
    }

    // MARK: - File Processing

    private func processSelectedFiles(_ urls: [URL]) async {
        isLoading = true

        var newFiles: [LocalAudioFile] = []
        let fileManager = FileManager.default

        for url in urls {
            // Start accessing security-scoped resource
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            // Get file size
            let attrs = try? fileManager.attributesOfItem(atPath: url.path)
            let size = attrs?[.size] as? Int64 ?? 0
            var file = LocalAudioFile(url: url, name: url.deletingPathExtension().lastPathComponent, size: size)
            file.duration = await getDuration(for: url)
            newFiles.append(file)
        }

        // Sort by size (larger files likely longer)
        newFiles.sort { $0.size > $1.size }

        // Add to existing files (avoiding duplicates)
        for newFile in newFiles {
            if !files.contains(where: { $0.url == newFile.url }) {
                files.append(newFile)
                if !isAlreadyImported(newFile) { selectedFileIDs.insert(newFile.id) }
            }
        }

        // Re-sort all files
        files.sort { $0.size > $1.size }

        isLoading = false

    }

    private func getDuration(for url: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            return duration.seconds.isFinite && duration.seconds > 0 ? duration.seconds : nil
        } catch {
            print("LocalAudioBrowser: Failed to get duration for \(url.lastPathComponent): \(error)")
            return nil
        }
    }
}

// MARK: - Document Picker

struct DocumentPickerView: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let allowsMultipleSelection: Bool
    let onPick: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = allowsMultipleSelection
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void

        init(onPick: @escaping ([URL]) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            // Do nothing, user cancelled
        }
    }
}
