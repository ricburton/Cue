//
//  SoundCloudTrackCache.swift
//  Cue
//
//  Disk-based cache for SoundCloud track metadata with TTL
//

import Foundation

/// Actor-based disk cache for SoundCloud track metadata
actor SoundCloudTrackCache {
    static let shared = SoundCloudTrackCache()

    // Increment version to clear cache when schema changes
    private static let cacheVersion = 1

    private let cacheDirectory: URL
    private let tracksFile: URL
    private let cacheExpirationHours: Double = 24

    struct CachedData: Codable {
        let tracks: [SoundCloudTrack]
        let timestamp: Date
    }

    private init() {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        cacheDirectory = documentsPath.appendingPathComponent("SoundCloudCache", isDirectory: true)
        tracksFile = cacheDirectory.appendingPathComponent("tracks.json")

        // Create directory if needed
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        // Check cache version and clear if outdated
        let versionKey = "SoundCloudTrackCacheVersion"
        let storedVersion = UserDefaults.standard.integer(forKey: versionKey)
        if storedVersion < SoundCloudTrackCache.cacheVersion {
            clearCacheSync()
            UserDefaults.standard.set(SoundCloudTrackCache.cacheVersion, forKey: versionKey)
            print("🎵 SoundCloudCache: Cleared old cache (version \(storedVersion) -> \(SoundCloudTrackCache.cacheVersion))")
        }

        print("🎵 SoundCloudCache: Initialized at \(cacheDirectory.path)")
    }

    /// Load cached tracks from disk (returns nil if cache is expired or doesn't exist)
    func loadCachedTracks() -> [SoundCloudTrack]? {
        guard FileManager.default.fileExists(atPath: tracksFile.path) else {
            print("🎵 SoundCloudCache: No cache file found")
            return nil
        }

        do {
            let data = try Data(contentsOf: tracksFile)
            let cached = try JSONDecoder().decode(CachedData.self, from: data)

            // Check if cache is still valid
            let hoursSinceCache = Date().timeIntervalSince(cached.timestamp) / 3600
            if hoursSinceCache > cacheExpirationHours {
                print("🎵 SoundCloudCache: Cache expired (\(String(format: "%.1f", hoursSinceCache))h old)")
                return nil
            }

            print("✅ SoundCloudCache: Loaded \(cached.tracks.count) tracks from cache (\(String(format: "%.1f", hoursSinceCache))h old)")
            return cached.tracks
        } catch {
            print("❌ SoundCloudCache: Failed to load cache: \(error)")
            return nil
        }
    }

    /// Load cached tracks regardless of TTL (for instant display while refreshing)
    func loadCachedTracksIgnoringExpiry() -> [SoundCloudTrack]? {
        guard FileManager.default.fileExists(atPath: tracksFile.path) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: tracksFile)
            let cached = try JSONDecoder().decode(CachedData.self, from: data)
            print("✅ SoundCloudCache: Loaded \(cached.tracks.count) tracks (ignoring expiry)")
            return cached.tracks
        } catch {
            print("❌ SoundCloudCache: Failed to load cache: \(error)")
            return nil
        }
    }

    /// Check if cache exists and is valid (not expired)
    func isCacheValid() -> Bool {
        guard FileManager.default.fileExists(atPath: tracksFile.path) else {
            return false
        }

        do {
            let data = try Data(contentsOf: tracksFile)
            let cached = try JSONDecoder().decode(CachedData.self, from: data)

            let hoursSinceCache = Date().timeIntervalSince(cached.timestamp) / 3600
            return hoursSinceCache <= cacheExpirationHours
        } catch {
            return false
        }
    }

    /// Get the age of the cache in hours (returns nil if no cache)
    func getCacheAge() -> Double? {
        guard FileManager.default.fileExists(atPath: tracksFile.path) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: tracksFile)
            let cached = try JSONDecoder().decode(CachedData.self, from: data)
            return Date().timeIntervalSince(cached.timestamp) / 3600
        } catch {
            return nil
        }
    }

    /// Save tracks to disk cache
    func saveTracks(_ tracks: [SoundCloudTrack]) {
        let cached = CachedData(tracks: tracks, timestamp: Date())

        do {
            let data = try JSONEncoder().encode(cached)
            try data.write(to: tracksFile)
            print("✅ SoundCloudCache: Saved \(tracks.count) tracks to cache")
        } catch {
            print("❌ SoundCloudCache: Failed to save cache: \(error)")
        }
    }

    /// Clear the cache
    func clearCache() {
        clearCacheSync()
    }

    /// Synchronous cache clear (for use in init)
    nonisolated private func clearCacheSync() {
        let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let cacheDir = documentsPath.appendingPathComponent("SoundCloudCache", isDirectory: true)
        try? FileManager.default.removeItem(at: cacheDir)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        print("🗑️ SoundCloudCache: Cache cleared")
    }
}
