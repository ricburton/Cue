//
//  CustomVideoPickerView.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI
import Photos
import AVFoundation
import Combine

struct CustomVideoPickerView: View {
    @Environment(\.dismiss) var dismiss
    @StateObject private var viewModel = CustomVideoPickerViewModel()
    @Binding var selectedVideos: [VideoItem]
    
    var body: some View {
        NavigationStack {
            ZStack {
                if viewModel.isLoading {
                    VStack(spacing: 16) {
                        ProgressView()
                            .scaleEffect(1.5)
                        Text("Loading videos...")
                            .font(.headline)
                            .foregroundColor(.secondary)
                    }
                } else if viewModel.videos.isEmpty {
                    VStack(spacing: 20) {
                        Image(systemName: "video.slash")
                            .font(.system(size: 60))
                            .foregroundColor(.gray)
                        Text("No videos found")
                            .font(.title2)
                            .foregroundColor(.gray)
                        Text("Showing only videos longer than 1 hour stored locally on iPhone")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                } else {
                    videoGrid
                }
            }
            .navigationTitle("Select Videos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                viewModel.requestPhotoLibraryAccess()
            }
        }
    }
    
    private var videoGrid: some View {
        GeometryReader { geometry in
            let screenWidth = geometry.size.width
            let spacing: CGFloat = 8
            let padding: CGFloat = 16
            let itemWidth = (screenWidth - padding * 2 - spacing * 2) / 3
            
            ScrollView {
                LazyVGrid(columns: [
                    GridItem(.fixed(itemWidth), spacing: spacing),
                    GridItem(.fixed(itemWidth), spacing: spacing),
                    GridItem(.fixed(itemWidth), spacing: spacing)
                ], spacing: spacing) {
                    ForEach(viewModel.videos) { video in
                        VideoPickerThumbnailView(
                            video: video,
                            size: itemWidth,
                            isSelected: selectedVideos.contains { $0.id == video.id }
                        ) {
                            toggleSelection(for: video)
                        }
                    }
                }
                .padding(padding)
            }
        }
    }
    
    private func toggleSelection(for video: VideoItem) {
        if let index = selectedVideos.firstIndex(where: { $0.id == video.id }) {
            selectedVideos.remove(at: index)
        } else {
            selectedVideos.append(video)
        }
    }
}

struct VideoPickerThumbnailView: View {
    let video: VideoItem
    let size: CGFloat
    let isSelected: Bool
    let onTap: () -> Void
    
    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .topTrailing) {
                // Thumbnail
                Group {
                    if let assetIdentifier = video.assetIdentifier {
                        VideoPlayerThumbnailView(assetIdentifier: assetIdentifier, size: CGSize(width: size, height: size))
                            .allowsHitTesting(false)
                            .frame(width: size, height: size)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else if let thumbnail = video.thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: size, height: size)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.gray.opacity(0.3))
                            .frame(width: size, height: size)
                            .overlay {
                                Image(systemName: "video.fill")
                                    .foregroundColor(.gray)
                                    .font(.title2)
                            }
                    }
                }
                
                // Selection indicator
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundColor(.blue)
                        .background(Color.white.clipShape(Circle()))
                        .padding(6)
                }
                
                // Duration overlay
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(formatDuration(video.duration))
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.7))
                            .cornerRadius(6)
                            .padding(4)
                    }
                }
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }
    
    private func formatDuration(_ duration: TimeInterval) -> String {
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        
        if hours > 0 {
            return String(format: "%dh %dm", hours, minutes)
        } else {
            return String(format: "%dm", minutes)
        }
    }
}

class CustomVideoPickerViewModel: ObservableObject {
    @Published var videos: [VideoItem] = []
    @Published var isLoading = false
    
    func requestPhotoLibraryAccess() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        
        switch status {
        case .authorized, .limited:
            loadVideos()
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { newStatus in
                DispatchQueue.main.async {
                    if newStatus == .authorized || newStatus == .limited {
                        self.loadVideos()
                    }
                }
            }
        default:
            print("Photo library access denied")
        }
    }
    
    private func loadVideos() {
        isLoading = true
        
        Task {
            // Fetch all video assets
            let fetchOptions = PHFetchOptions()
            fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let allVideos = PHAsset.fetchAssets(with: .video, options: fetchOptions)
            
            print("Found \(allVideos.count) total videos")
            
            // Filter videos longer than 1 hour (3600 seconds)
            var eligibleAssets: [PHAsset] = []
            for index in 0..<allVideos.count {
                let asset = allVideos.object(at: index)
                guard asset.mediaType == .video else { continue }
                
                let duration = asset.duration
                if duration >= 3600 { // 1 hour or longer
                    eligibleAssets.append(asset)
                }
            }
            
            print("Found \(eligibleAssets.count) videos >= 1 hour")
            
            // Check which ones are stored locally (not iCloud)
            var videoItems: [VideoItem] = []
            
            for asset in eligibleAssets {
                // Check if video is local
                let isLocal = await checkIfVideoIsLocal(asset)
                if !isLocal {
                    continue
                }
                
                // Create video item
                let duration = asset.duration
                let name = asset.value(forKey: "filename") as? String ?? "Video"
                let identifier = asset.localIdentifier
                let placeholderURL = URL(string: "placeholder://\(identifier)")!
                
                let videoItem = VideoItem(
                    id: identifier,
                    name: name,
                    url: placeholderURL,
                    thumbnail: nil, // Will load thumbnails later
                    duration: duration,
                    assetIdentifier: identifier
                )
                videoItems.append(videoItem)
            }
            
            // Update UI on main thread
            await MainActor.run {
                self.videos = videoItems.sorted { $0.duration > $1.duration }
                self.isLoading = false
                print("Loaded \(self.videos.count) videos")
            }
            
            // Load thumbnails in background
            await loadThumbnails(for: videoItems)
        }
    }
    
    private func checkIfVideoIsLocal(_ asset: PHAsset) async -> Bool {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = false
        options.deliveryMode = .fastFormat
        
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestAVAsset(
                forVideo: asset,
                options: options
            ) { avAsset, _, info in
                // Check for errors
                if let info = info, let error = info[PHImageErrorKey] as? Error {
                    let errorDescription = error.localizedDescription.lowercased()
                    if errorDescription.contains("network") ||
                       errorDescription.contains("cloud") ||
                       errorDescription.contains("unavailable") {
                        continuation.resume(returning: false)
                        return
                    }
                }
                
                // If we got an asset, it's local
                continuation.resume(returning: avAsset != nil)
            }
        }
    }
    
    private func loadThumbnails(for videoItems: [VideoItem]) async {
        let maxConcurrent = 5
        var currentIndex = 0
        
        while currentIndex < videoItems.count {
            let batchSize = min(maxConcurrent, videoItems.count - currentIndex)
            let batch = Array(videoItems[currentIndex..<(currentIndex + batchSize)])
            
            await withTaskGroup(of: (String, UIImage?).self) { group in
                for video in batch {
                    group.addTask {
                        if let assetIdentifier = video.assetIdentifier {
                            let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
                            if let asset = fetchResult.firstObject {
                                let thumbnail = await self.generateThumbnail(for: asset)
                                return (video.id, thumbnail)
                            }
                        }
                        return (video.id, nil)
                    }
                }
                
                var updatedVideos = self.videos
                for await (videoId, thumbnail) in group {
                    if let index = updatedVideos.firstIndex(where: { $0.id == videoId }) {
                        updatedVideos[index] = VideoItem(
                            id: updatedVideos[index].id,
                            name: updatedVideos[index].name,
                            url: updatedVideos[index].url,
                            thumbnail: thumbnail,
                            duration: updatedVideos[index].duration,
                            assetIdentifier: updatedVideos[index].assetIdentifier
                        )
                    }
                }
                
                await MainActor.run {
                    self.videos = updatedVideos
                }
            }
            
            currentIndex += batchSize
        }
    }
    
    private func generateThumbnail(for asset: PHAsset) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = false
        options.deliveryMode = .opportunistic
        options.isNetworkAccessAllowed = false
        options.resizeMode = .fast
        
        let size = UIScreen.main.bounds.width / 3
        
        return await withCheckedContinuation { continuation in
            var hasResumed = false
            
            let requestId = PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: size, height: size),
                contentMode: .aspectFill,
                options: options
            ) { image, info in
                guard !hasResumed else { return }
                
                if let info = info {
                    if let cancelled = info[PHImageCancelledKey] as? Bool, cancelled {
                        hasResumed = true
                        continuation.resume(returning: nil)
                        return
                    }
                    if let degraded = info[PHImageResultIsDegradedKey] as? Bool, degraded {
                        return // Wait for non-degraded version
                    }
                }
                
                hasResumed = true
                continuation.resume(returning: image)
            }
            
            // Timeout after 5 seconds
            Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !hasResumed {
                    PHImageManager.default().cancelImageRequest(requestId)
                    hasResumed = true
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
