//
//  AudioTabView.swift
//  Cue
//
//  Tab view for imported audio files with grid display
//

import SwiftUI

struct AudioTabView: View {
    @StateObject private var service = AudioFileService.shared
    @State private var selectedFile: AudioFile?
    @State private var showLocalBrowser = false
    @State private var showDropboxBrowser = false
    @State private var showGoogleDriveBrowser = false
    @State private var showDeleteConfirmation = false
    @State private var fileToDelete: AudioFile?

    // Playback restoration
    @Binding var shouldRestorePlayback: Bool
    @Binding var restoredState: PlaybackState?

    var body: some View {
        NavigationStack {
            ZStack {
                if service.audioFiles.isEmpty && !service.isLoading {
                    // Empty state
                    AudioEmptyStateView(
                        onImportFiles: { showLocalBrowser = true },
                        onImportDropbox: { showDropboxBrowser = true },
                        onImportGoogleDrive: { showGoogleDriveBrowser = true }
                    )
                } else {
                    // Grid view
                    audioGridView
                }

                // Loading overlay
                if service.isLoading {
                    ProgressView("Importing...")
                        .padding()
                        .background(.ultraThinMaterial)
                        .cornerRadius(12)
                }
            }
            .navigationTitle("Audio")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showLocalBrowser = true
                        } label: {
                            Label("Local Files", systemImage: "folder")
                        }

                        Button {
                            showDropboxBrowser = true
                        } label: {
                            Label("Dropbox", systemImage: "shippingbox.fill")
                        }

                        Button {
                            showGoogleDriveBrowser = true
                        } label: {
                            Label("Google Drive", systemImage: "externaldrive.fill")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showLocalBrowser) {
                LocalAudioBrowserView(
                    onImport: { urls in
                        showLocalBrowser = false
                        Task {
                            for url in urls {
                                await service.importFile(from: url, sourceType: .local)
                            }
                        }
                    },
                    onDismiss: {
                        showLocalBrowser = false
                    }
                )
            }
            .sheet(isPresented: $showDropboxBrowser) {
                CloudFileBrowserView(
                    provider: .dropbox,
                    onImport: { url, sourceType in
                        await service.importFile(from: url, sourceType: sourceType)
                    },
                    onDismiss: {
                        showDropboxBrowser = false
                    }
                )
            }
            .sheet(isPresented: $showGoogleDriveBrowser) {
                CloudFileBrowserView(
                    provider: .googleDrive,
                    onImport: { url, sourceType in
                        await service.importFile(from: url, sourceType: sourceType)
                    },
                    onDismiss: {
                        showGoogleDriveBrowser = false
                    }
                )
            }
            .fullScreenCover(item: $selectedFile) { file in
                AudioPlayerView(
                    file: file,
                    allFiles: service.audioFiles,
                    onDismiss: {
                        selectFile(nil)
                    },
                    onFileChange: { newFile in
                        selectFile(newFile)
                    }
                )
            }
            .alert("Import Error", isPresented: .init(
                get: { service.importError != nil },
                set: { if !$0 { service.importError = nil } }
            )) {
                Button("OK") {
                    service.importError = nil
                }
            } message: {
                Text(service.importError ?? "")
            }
            .confirmationDialog(
                "Delete Audio File",
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    if let file = fileToDelete {
                        service.removeFile(file)
                    }
                    fileToDelete = nil
                }
                Button("Cancel", role: .cancel) {
                    fileToDelete = nil
                }
            } message: {
                if let file = fileToDelete {
                    Text("Remove \"\(file.title)\" from your library?")
                }
            }
        }
        .onAppear {
            // Continue can set the intent before this lazy tab is mounted.
            restorePlaybackIfRequested()
        }
        .onChange(of: service.audioFiles) { _, _ in
            restorePlaybackIfRequested()
        }
        .onChange(of: shouldRestorePlayback) { _, _ in
            restorePlaybackIfRequested()
        }
    }

    // MARK: - Grid View

    private var audioGridView: some View {
        GeometryReader { geometry in
            let spacing: CGFloat = 16
            let padding: CGFloat = 16
            let columns = 2
            let totalSpacing = spacing * CGFloat(columns - 1) + padding * 2
            let itemWidth = (geometry.size.width - totalSpacing) / CGFloat(columns)
            let itemHeight = itemWidth * 0.75

            ScrollView {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: spacing),
                        GridItem(.flexible(), spacing: spacing)
                    ],
                    spacing: spacing
                ) {
                    ForEach(service.audioFiles) { file in
                        AudioFileThumbnailView(
                            file: file,
                            width: itemWidth,
                            height: itemHeight
                        ) {
                            selectFile(file)
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                fileToDelete = file
                                showDeleteConfirmation = true
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(padding)
            }
        }
    }

    // MARK: - Playback Restoration

    private func selectFile(_ file: AudioFile?) {
        restoredState = nil
        shouldRestorePlayback = false
        selectedFile = file
    }

    private func restorePlaybackIfRequested() {
        if shouldRestorePlayback, let state = restoredState, state.source == .audioFile {
            restorePlayback(state: state)
        }
    }

    private func restorePlayback(state: PlaybackState) {
        // Find the audio file by identifier
        guard let file = service.audioFiles.first(where: { $0.id == state.identifier }) else {
            print("AudioTabView: Could not find file to restore: \(state.identifier)")
            if !state.identifier.hasPrefix("catalog:") { shouldRestorePlayback = false }
            return
        }

        print("AudioTabView: Restoring playback for \(file.title) at \(Int(state.position))s")
        selectedFile = file
        shouldRestorePlayback = false
    }
}

// MARK: - Preview

#Preview {
    AudioTabView(
        shouldRestorePlayback: .constant(false),
        restoredState: .constant(nil)
    )
}
