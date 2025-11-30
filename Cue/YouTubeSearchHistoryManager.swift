//
//  YouTubeSearchHistoryManager.swift
//  Cue
//
//  Manages saved artist searches for the "My Artists" feed
//

import Foundation
import Combine

class YouTubeSearchHistoryManager: ObservableObject {
    static let shared = YouTubeSearchHistoryManager()

    @Published var savedArtists: [SavedArtist] = []
    @Published var myArtistsVideos: [YouTubeVideo] = []
    @Published var isLoadingMyArtists = false

    private let artistsKey = "youtube_saved_artists"

    private init() {
        loadArtists()
    }

    // MARK: - Saved Artist Model

    struct SavedArtist: Codable, Identifiable, Hashable {
        let id: UUID
        let name: String
        let addedAt: Date

        init(name: String) {
            self.id = UUID()
            self.name = name
            self.addedAt = Date()
        }
    }

    // MARK: - Public API

    func isArtistSaved(_ name: String) -> Bool {
        let normalizedName = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return savedArtists.contains { $0.name.lowercased() == normalizedName }
    }

    func saveArtist(_ name: String) {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedName.isEmpty, !isArtistSaved(normalizedName) else { return }

        let artist = SavedArtist(name: normalizedName)
        savedArtists.insert(artist, at: 0)
        persistArtists()
        print("YouTube Artists: Saved '\(normalizedName)'")
    }

    func removeArtist(_ artist: SavedArtist) {
        savedArtists.removeAll { $0.id == artist.id }
        persistArtists()
        print("YouTube Artists: Removed '\(artist.name)'")
    }

    func removeArtistByName(_ name: String) {
        let normalizedName = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        savedArtists.removeAll { $0.name.lowercased() == normalizedName }
        persistArtists()
        print("YouTube Artists: Removed '\(name)'")
    }

    func toggleArtist(_ name: String) {
        if isArtistSaved(name) {
            removeArtistByName(name)
        } else {
            saveArtist(name)
        }
    }

    /// Fetches videos for all saved artists and combines them
    func fetchMyArtistsVideos() async {
        guard !savedArtists.isEmpty else {
            await MainActor.run {
                self.myArtistsVideos = []
                self.isLoadingMyArtists = false
            }
            return
        }

        await MainActor.run {
            self.isLoadingMyArtists = true
        }

        var allVideos: [YouTubeVideo] = []
        let service = YouTubeService.shared

        // Fetch videos for each saved artist
        for artist in savedArtists {
            do {
                let videos = try await service.searchCustomQuery(artist.name)
                allVideos.append(contentsOf: videos)
                print("YouTube Artists: Found \(videos.count) videos for '\(artist.name)'")
            } catch {
                print("YouTube Artists: Error fetching '\(artist.name)': \(error)")
            }
        }

        // Remove duplicates by video ID
        var seenIds = Set<String>()
        let uniqueVideos = allVideos.filter { video in
            if seenIds.contains(video.id) {
                return false
            }
            seenIds.insert(video.id)
            return true
        }

        // Sort by view count (most popular first)
        let sortedVideos = uniqueVideos.sorted { ($0.viewCount ?? 0) > ($1.viewCount ?? 0) }

        await MainActor.run {
            self.myArtistsVideos = sortedVideos
            self.isLoadingMyArtists = false
            print("YouTube Artists: Total \(sortedVideos.count) unique videos from \(self.savedArtists.count) artists")
        }
    }

    // MARK: - Persistence

    private func persistArtists() {
        do {
            let data = try JSONEncoder().encode(savedArtists)
            UserDefaults.standard.set(data, forKey: artistsKey)
            print("YouTube Artists: Saved \(savedArtists.count) artists")
        } catch {
            print("YouTube Artists: Failed to save - \(error)")
        }
    }

    private func loadArtists() {
        guard let data = UserDefaults.standard.data(forKey: artistsKey) else {
            print("YouTube Artists: No saved artists found")
            return
        }

        do {
            savedArtists = try JSONDecoder().decode([SavedArtist].self, from: data)
            print("YouTube Artists: Loaded \(savedArtists.count) artists")
        } catch {
            print("YouTube Artists: Failed to load - \(error)")
        }
    }
}
