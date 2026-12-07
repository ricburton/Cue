import SwiftUI
import Photos
import AVFoundation

/// Gallery-only marker. Discovering availability must never fetch media bytes.
struct LocalMediaBadge: View {
    private let item: CatalogMediaItem?
    private let url: URL?
    private let photoIdentifier: String?
    @ObservedObject private var transfers = CatalogMediaTransfer.shared
    @ObservedObject private var localVideos = CatalogLocalVideos.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var importedFileAvailable = false

    init(item: CatalogMediaItem) {
        self.item = item
        url = nil
        photoIdentifier = nil
    }

    init(video: VideoItem) {
        item = video.catalogItem
        url = video.url
        photoIdentifier = video.assetIdentifier ?? (video.url.scheme == "placeholder" ? video.id : nil)
    }

    init(audio: AudioFile) {
        item = audio.catalogItem
        url = audio.catalogItem == nil ? audio.fileURL : nil
        photoIdentifier = nil
    }

    private var available: Bool {
        if let item { return transfers.localURL(for: item) != nil }
        return importedFileAvailable
    }

    var body: some View {
        ZStack {
            if available {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(.black.opacity(0.55), in: Circle())
                    .accessibilityLabel("On this device")
                    .accessibilityIdentifier("media.local.\(item?.id ?? photoIdentifier ?? url?.lastPathComponent ?? "file")")
            }
        }
        .frame(width: available ? 20 : 0, height: available ? 20 : 0)
        .allowsHitTesting(false)
        .task(id: "\(item?.sha256 ?? photoIdentifier ?? url?.absoluteString ?? "")|\(scenePhase)") {
            guard item == nil, scenePhase == .active else { return }
            importedFileAvailable = false
            if let photoIdentifier {
                let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                guard status == .authorized || status == .limited,
                      let photo = PHAsset.fetchAssets(withLocalIdentifiers: [photoIdentifier], options: nil).firstObject else { return }
                let localURL: URL? = await withCheckedContinuation { continuation in
                    let options = PHVideoRequestOptions()
                    options.isNetworkAccessAllowed = false
                    options.version = .original
                    PHImageManager.default().requestAVAsset(forVideo: photo, options: options) { asset, _, _ in
                        continuation.resume(returning: (asset as? AVURLAsset)?.url)
                    }
                }
                guard !Task.isCancelled else { return }
                importedFileAvailable = localURL.map(Self.isLocalFile) ?? false
            } else if let url {
                importedFileAvailable = Self.isLocalFile(url)
            }
        }
    }

    private static func isLocalFile(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        if values?.isUbiquitousItem == true,
           values?.ubiquitousItemDownloadingStatus != .current,
           values?.ubiquitousItemDownloadingStatus != .downloaded { return false }
        return (CatalogLocalFileStamp.read(url)?.size ?? 0) > 0
    }
}
