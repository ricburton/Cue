//
//  CustomVideoPickerView.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI
import PhotosUI
import Photos
import AVFoundation

struct CustomVideoPickerView: View {
    @Binding var selectedVideos: [VideoItem]
    @State private var selectedItems: [PhotosPickerItem] = []
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = false
    
    var body: some View {
        NavigationView {
            VStack {
                if isLoading {
                    VStack(spacing: 20) {
                        ProgressView()
                        Text("Loading videos...")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    PhotosPicker(
                        selection: $selectedItems,
                        maxSelectionCount: nil,
                        matching: .videos
                    ) {
                        VStack(spacing: 20) {
                            Image(systemName: "video.badge.plus")
                                .font(.system(size: 60))
                                .foregroundColor(.blue)
                            Text("Select Videos")
                                .font(.title2)
                                .fontWeight(.medium)
                            Text("Choose videos from your photo library")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.gray.opacity(0.1))
                        .cornerRadius(12)
                        .padding()
                    }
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
                        Task {
                            await processSelectedVideos()
                        }
                    }
                    .disabled(selectedItems.isEmpty || isLoading)
                }
            }
        }
    }
    
    private func processSelectedVideos() async {
        isLoading = true
        
        for item in selectedItems {
            if let assetIdentifier = item.itemIdentifier {
                // Get PHAsset for the selected item
                let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
                guard let asset = fetchResult.firstObject else { continue }
                
                // Get video duration
                let duration = asset.duration
                
                // Generate thumbnail
                let imageManager = PHImageManager.default()
                let requestOptions = PHImageRequestOptions()
                requestOptions.isSynchronous = true
                requestOptions.deliveryMode = .highQualityFormat
                
                var thumbnail: UIImage?
                imageManager.requestImage(
                    for: asset,
                    targetSize: CGSize(width: 300, height: 300),
                    contentMode: .aspectFill,
                    options: requestOptions
                ) { image, _ in
                    thumbnail = image
                }
                
                // Create placeholder URL (will be resolved when needed)
                let placeholderURL = URL(string: "placeholder://\(assetIdentifier)")!
                
                // Create video item
                let videoItem = VideoItem(
                    name: "Video",
                    url: placeholderURL,
                    duration: duration,
                    thumbnail: thumbnail,
                    assetIdentifier: assetIdentifier
                )
                
                // Add to selected videos on main thread
                await MainActor.run {
                    selectedVideos.append(videoItem)
                }
            }
        }
        
        isLoading = false
        dismiss()
    }
}