//
//  VideoPlayerViewModel.swift
//  Cue
//
//  Created by Richard Burton on 11/8/25.
//

import Foundation
import SwiftUI

class VideoPlayerViewModel: ObservableObject {
    @Published var videos: [VideoItem] = []
    
    init() {
        loadVideos()
    }
    
    private func loadVideos() {
        // Load saved videos from UserDefaults or other persistence
        if let data = UserDefaults.standard.data(forKey: "SavedVideos"),
           let savedVideos = try? JSONDecoder().decode([VideoItem].self, from: data) {
            videos = savedVideos
        }
    }
    
    func saveVideos() {
        // Save videos to UserDefaults
        if let data = try? JSONEncoder().encode(videos) {
            UserDefaults.standard.set(data, forKey: "SavedVideos")
        }
    }
    
    func addVideo(_ video: VideoItem) {
        videos.append(video)
        saveVideos()
    }
    
    func removeVideo(at index: Int) {
        videos.remove(at: index)
        saveVideos()
    }
}