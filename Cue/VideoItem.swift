//
//  VideoItem.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import Foundation
import UIKit

struct VideoItem: Identifiable, Equatable {
    let id: String
    let name: String
    let url: URL
    let thumbnail: UIImage?
    let duration: TimeInterval
    let catalogItem: CatalogMediaItem?
    let assetIdentifier: String? // For lazy loading video URL
    
    init(id: String, name: String, url: URL, thumbnail: UIImage?, duration: TimeInterval, assetIdentifier: String? = nil, catalogItem: CatalogMediaItem? = nil) {
        self.catalogItem = catalogItem
        self.id = id
        self.name = name
        self.url = url
        self.thumbnail = thumbnail
        self.duration = duration
        self.assetIdentifier = assetIdentifier
    }
    
    var imageSource: VideoImageSource {
        VideoImageSource(assetIdentifier: assetIdentifier ?? id, catalogItem: catalogItem)
    }

    // Equatable conformance - compare by ID since UIImage doesn't conform to Equatable
    static func == (lhs: VideoItem, rhs: VideoItem) -> Bool {
        return lhs.id == rhs.id
    }
}