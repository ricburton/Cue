//
//  VideoItem.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import Foundation
import UIKit

struct VideoItem: Identifiable, Codable {
    let id = UUID()
    let name: String
    let url: URL
    let duration: TimeInterval
    let thumbnail: UIImage?
    let assetIdentifier: String?
    
    enum CodingKeys: String, CodingKey {
        case name, url, duration, assetIdentifier
    }
    
    init(name: String, url: URL, duration: TimeInterval, thumbnail: UIImage? = nil, assetIdentifier: String? = nil) {
        self.name = name
        self.url = url
        self.duration = duration
        self.thumbnail = thumbnail
        self.assetIdentifier = assetIdentifier
    }
    
    // Custom encoding (thumbnail is not codable)
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(url, forKey: .url)
        try container.encode(duration, forKey: .duration)
        try container.encodeIfPresent(assetIdentifier, forKey: .assetIdentifier)
    }
    
    // Custom decoding (thumbnail will be nil)
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        url = try container.decode(URL.self, forKey: .url)
        duration = try container.decode(TimeInterval.self, forKey: .duration)
        assetIdentifier = try container.decodeIfPresent(String.self, forKey: .assetIdentifier)
        thumbnail = nil
    }
}