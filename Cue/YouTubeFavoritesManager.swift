//
//  YouTubeFavoritesManager.swift
//  Cue
//
//  Manages locally saved favorite YouTube videos
//

import Foundation
import Combine

class YouTubeFavoritesManager: ObservableObject {
    static let shared = YouTubeFavoritesManager()

    @Published var favorites: [YouTubeVideo] = []

    private let favoritesKey = "youtube_favorites"

    private init() {
        loadFavorites()
    }

    // MARK: - Public API

    func isFavorite(_ video: YouTubeVideo) -> Bool {
        favorites.contains(where: { $0.id == video.id })
    }

    func toggleFavorite(_ video: YouTubeVideo) {
        if isFavorite(video) {
            removeFavorite(video)
        } else {
            addFavorite(video)
        }
    }

    func addFavorite(_ video: YouTubeVideo) {
        guard !isFavorite(video) else { return }
        favorites.insert(video, at: 0) // Add to beginning
        saveFavorites()
        print("YouTube Favorites: Added '\(video.title)'")
    }

    func removeFavorite(_ video: YouTubeVideo) {
        favorites.removeAll(where: { $0.id == video.id })
        saveFavorites()
        print("YouTube Favorites: Removed '\(video.title)'")
    }

    // MARK: - Persistence

    private func saveFavorites() {
        do {
            let data = try JSONEncoder().encode(favorites)
            UserDefaults.standard.set(data, forKey: favoritesKey)
            print("YouTube Favorites: Saved \(favorites.count) favorites")
        } catch {
            print("YouTube Favorites: Failed to save - \(error)")
        }
    }

    private func loadFavorites() {
        guard let data = UserDefaults.standard.data(forKey: favoritesKey) else {
            print("YouTube Favorites: No saved favorites found")
            return
        }

        do {
            favorites = try JSONDecoder().decode([YouTubeVideo].self, from: data)
            print("YouTube Favorites: Loaded \(favorites.count) favorites")
        } catch {
            print("YouTube Favorites: Failed to load - \(error)")
        }
    }
}
