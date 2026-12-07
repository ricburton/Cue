//
//  AudioFileThumbnailView.swift
//  Cue
//
//  Grid thumbnail view for audio files
//

import SwiftUI

struct AudioFileThumbnailView: View {
    let file: AudioFile
    let width: CGFloat
    let height: CGFloat
    let onTap: () -> Void

    // Generate consistent gradient based on file ID
    private var gradientColors: [Color] {
        let hash = file.id.hashValue
        let hue1 = Double(abs(hash % 360)) / 360.0
        let hue2 = Double(abs((hash >> 8) % 360)) / 360.0

        return [
            Color(hue: hue1, saturation: 0.6, brightness: 0.8),
            Color(hue: hue2, saturation: 0.7, brightness: 0.5)
        ]
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                // Artwork or gradient placeholder
                ZStack {
                    if let artwork = file.artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: width, height: height)
                            .clipped()
                    } else {
                        // Gradient placeholder with waveform icon
                        LinearGradient(
                            gradient: Gradient(colors: gradientColors),
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: width, height: height)
                        .overlay {
                            Image(systemName: "waveform")
                                .font(.system(size: 40))
                                .foregroundColor(.white.opacity(0.5))
                        }
                    }

                    // Duration badge
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(file.formattedDuration)
                                .font(.caption2)
                                .fontWeight(.medium)
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.7))
                                .cornerRadius(4)
                                .padding(6)
                        }
                    }
                }
                .frame(width: width, height: height)
                .cornerRadius(12)
                .overlay(alignment: .topTrailing) { LocalMediaBadge(audio: file).padding(6) }

                // Title and artist
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.title)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.primary)
                        .lineLimit(2)

                    if let artist = file.artist {
                        Text(artist)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(width: width, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Empty State View

struct AudioEmptyStateView: View {
    let onImportFiles: () -> Void
    let onImportDropbox: () -> Void
    let onImportGoogleDrive: () -> Void

    // Convenience initializer for backwards compatibility
    init(onImport: @escaping () -> Void) {
        self.onImportFiles = onImport
        self.onImportDropbox = {}
        self.onImportGoogleDrive = {}
    }

    init(onImportFiles: @escaping () -> Void,
         onImportDropbox: @escaping () -> Void,
         onImportGoogleDrive: @escaping () -> Void) {
        self.onImportFiles = onImportFiles
        self.onImportDropbox = onImportDropbox
        self.onImportGoogleDrive = onImportGoogleDrive
    }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: "waveform.circle")
                .font(.system(size: 80))
                .foregroundColor(.gray.opacity(0.5))

            VStack(spacing: 8) {
                Text("No Audio Mixes")
                    .font(.title2)
                    .fontWeight(.semibold)
                    .foregroundColor(.primary)

                Text("Import long-form audio mixes (1 hour+)\nfrom Files, iCloud, Dropbox, or Google Drive")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }

            Menu {
                Button(action: onImportFiles) {
                    Label("Files", systemImage: "folder")
                }

                Button(action: onImportDropbox) {
                    Label("Dropbox", systemImage: "shippingbox.fill")
                }

                Button(action: onImportGoogleDrive) {
                    Label("Google Drive", systemImage: "externaldrive.fill")
                }
            } label: {
                HStack {
                    Image(systemName: "plus.circle.fill")
                    Text("Import Audio")
                }
                .font(.headline)
                .foregroundColor(.white)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(
                    LinearGradient(
                        gradient: Gradient(colors: [.purple, .blue]),
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .cornerRadius(25)
            }

            Spacer()
        }
        .padding()
    }
}

// MARK: - Preview

#Preview {
    AudioFileThumbnailView(
        file: AudioFile(
            id: "test",
            title: "Deep House Mix Vol. 1",
            artist: "DJ Example",
            duration: 7200,
            fileBookmarkData: Data(),
            sourceType: .files,
            importedAt: Date(),
            artworkData: nil
        ),
        width: 160,
        height: 120,
        onTap: {}
    )
}
