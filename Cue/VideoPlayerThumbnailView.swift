//
//  VideoPlayerThumbnailView.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import SwiftUI
import Photos
import AVFoundation

struct VideoPlayerThumbnailView: UIViewRepresentable {
    let assetIdentifier: String
    let size: CGFloat
    
    func makeUIView(context: Context) -> ThumbnailView {
        let view = ThumbnailView()
        view.backgroundColor = .clear
        return view
    }
    
    func updateUIView(_ uiView: ThumbnailView, context: Context) {
        uiView.loadThumbnail(assetIdentifier: assetIdentifier, size: size)
    }
    
    class ThumbnailView: UIView {
        private var imageView: UIImageView?
        
        override init(frame: CGRect) {
            super.init(frame: frame)
            setupImageView()
        }
        
        required init?(coder: NSCoder) {
            super.init(coder: coder)
            setupImageView()
        }
        
        private func setupImageView() {
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(imageView)
            
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: topAnchor),
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
                imageView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            
            self.imageView = imageView
        }
        
        func loadThumbnail(assetIdentifier: String, size: CGFloat) {
            let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
            guard let asset = fetchResult.firstObject else { return }
            
            let imageManager = PHImageManager.default()
            let requestOptions = PHImageRequestOptions()
            requestOptions.deliveryMode = .highQualityFormat
            requestOptions.isNetworkAccessAllowed = true
            
            let targetSize = CGSize(width: size * UIScreen.main.scale, height: size * UIScreen.main.scale)
            
            imageManager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: requestOptions
            ) { [weak self] image, _ in
                DispatchQueue.main.async {
                    self?.imageView?.image = image
                }
            }
        }
    }
}