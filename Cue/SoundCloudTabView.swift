    //
//  SoundCloudTabView.swift
//  Cue
//
//  Main SoundCloud tab interface
//

import SwiftUI

struct SoundCloudTabView: View {
    @StateObject private var service = SoundCloudService.shared
    @State private var tracks: [SoundCloudTrack] = []
    @State private var isLoading = false
    @State private var showAuthView = false
    @State private var selectedTrack: SoundCloudTrack?
    @State private var trackArtwork: [Int: UIImage] = [:]
    @State private var errorMessage: String?
    @State private var loadTask: Task<Void, Never>? // Track loading task to prevent concurrent loads

    @Binding var shouldRestorePlayback: Bool
    @Binding var restoredState: PlaybackState?

    init(shouldRestorePlayback: Binding<Bool> = .constant(false), restoredState: Binding<PlaybackState?> = .constant(nil)) {
        self._shouldRestorePlayback = shouldRestorePlayback
        self._restoredState = restoredState
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if isLoading && tracks.isEmpty {
                    // Show loading state FIRST to avoid flashing empty state
                    ProgressView()
                        .scaleEffect(1.5)
                } else if !service.isAuthenticated {
                    // Not connected state
                    VStack(spacing: 24) {
                        Image(systemName: "waveform.circle")
                            .font(.system(size: 80))
                            .foregroundColor(.orange.opacity(0.8))
                        
                        Text("Connect to SoundCloud")
                            .font(.title2)
                            .fontWeight(.semibold)
                        
                        Text("Access your liked tracks and long mixes over 1 hour")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        
                        Button(action: {
                            showAuthView = true
                        }) {
                            HStack {
                                Image(systemName: "link")
                                Text("Connect Account")
                            }
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding(.horizontal, 32)
                            .padding(.vertical, 16)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            gradient: Gradient(colors: [
                                                Color(hex: "ff5500"),
                                                Color(hex: "ff3300")
                                            ]),
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                            )
                            .shadow(color: Color(hex: "ff5500").opacity(0.5), radius: 12, x: 0, y: 4)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage = errorMessage {
                    VStack(spacing: 20) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 60))
                            .foregroundColor(.orange)
                        Text("Error Loading Tracks")
                            .font(.title2)
                            .foregroundColor(.primary)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)

                        // Show appropriate button based on error type
                        if errorMessage.contains("authenticated") || errorMessage.contains("Unauthorized") {
                            Button(action: {
                                self.errorMessage = nil
                                service.logout() // Clear bad token
                                showAuthView = true
                            }) {
                                HStack {
                                    Image(systemName: "link")
                                    Text("Reconnect Account")
                                }
                                .font(.headline)
                                .foregroundColor(.white)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color.orange)
                                )
                            }
                        } else {
                            Button("Try Again") {
                                self.errorMessage = nil
                                loadTracks()
                            }
                            .padding()
                        }
                    }
                } else if tracks.isEmpty {
                    VStack(spacing: 20) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 60))
                            .foregroundColor(.gray)
                        Text("No streamable mixes found")
                            .font(.title2)
                            .foregroundColor(.gray)
                        Text("Like some tracks over 1 hour on SoundCloud that are available for streaming")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Text("Note: Some tracks may be geo-blocked or behind paywalls")
                            .font(.caption)
                            .foregroundColor(.secondary.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                } else {
                    VStack {
                        Text("🎵 \(tracks.count) streamable mixes (1hr+)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.top, 8)
                        trackListView
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("SoundCloud")
            .toolbar {
                if service.isAuthenticated {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            Button(action: {
                                tracks = [] // Clear tracks to force reload
                                loadTracks()
                            }) {
                                Label("Refresh", systemImage: "arrow.clockwise")
                            }
                            Divider()
                            Button(role: .destructive, action: {
                                service.logout()
                                tracks = []
                                errorMessage = nil
                            }) {
                                Label("Disconnect", systemImage: "rectangle.portrait.and.arrow.right")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .sheet(isPresented: $showAuthView) {
                SoundCloudAuthView()
            }
            .fullScreenCover(item: $selectedTrack) { track in
                SoundCloudPlayerView(
                    track: track,
                    allTracks: tracks,
                    onDismiss: {
                        selectedTrack = nil
                        // Clear playback state - user manually dismissed
                        PlaybackStateManager.shared.clearState()
                        print("🗑️ Cleared SoundCloud playback state on user dismiss")
                    },
                    onTrackChange: { newTrack in
                        selectedTrack = newTrack
                    }
                )
            }
            .task(id: service.isAuthenticated) {
                // Use task modifier - more reliable than onChange/onAppear combo
                // This automatically cancels and restarts when auth state changes
                print("📋 Task triggered for auth state: \(service.isAuthenticated)")

                if service.isAuthenticated && tracks.isEmpty {
                    print("📋 Will load tracks (authenticated and empty)")
                    // Small delay to let view settle
                    try? await Task.sleep(nanoseconds: 100_000_000) // 0.1s

                    if !Task.isCancelled {
                        loadTracks()
                    }
                }
            }
            .onChange(of: tracks) { oldValue, newValue in
                // When tracks are loaded, check if we should restore playback
                if shouldRestorePlayback, let state = restoredState, state.source == .soundcloud {
                    restoreSoundCloudPlayback(state: state)
                }
            }
        }
    }

    private func restoreSoundCloudPlayback(state: PlaybackState) {
        // Find the track with the matching ID
        guard let trackId = Int(state.identifier),
              let track = tracks.first(where: { $0.id == trackId }) else {
            print("⚠️ Could not find SoundCloud track with ID: \(state.identifier)")
            shouldRestorePlayback = false
            return
        }

        print("✅ Restoring SoundCloud playback: \(track.title) at \(state.position)s")

        // Open the track to start playback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.selectedTrack = track
            self.shouldRestorePlayback = false

            // The SoundCloudPlayerView will seek to the position and auto-play
        }
    }
    
    private var trackListView: some View {
        ScrollView {
            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 16),
                GridItem(.flexible(), spacing: 16)
            ], spacing: 16) {
                ForEach(tracks) { track in
                    TrackThumbnailView(
                        track: track,
                        artwork: trackArtwork[track.id],
                        width: 180,
                        height: 120
                    ) {
                        selectedTrack = track
                    }
                }
            }
            .padding()
        }
    }
    
    private func loadTracks() {
        print("🔄 SoundCloud: Starting to load tracks...")
        print("🔄 SoundCloud: Current tracks count: \(tracks.count)")
        print("🔄 SoundCloud: isLoading: \(isLoading)")
        print("🔄 SoundCloud: isAuthenticated: \(service.isAuthenticated)")
        print("🔄 SoundCloud: Token present: \(service.accessToken != nil)")

        // Cancel any existing load task
        loadTask?.cancel()
        print("🔄 SoundCloud: Cancelled previous load task if any")

        isLoading = true
        errorMessage = nil

        loadTask = Task {
            // First validate the token
            let tokenValid = await service.validateToken()
            if !tokenValid {
                print("❌ SoundCloud: Token validation failed")
                await MainActor.run {
                    self.isLoading = false
                    self.errorMessage = "Session expired. Please reconnect your account."
                }
                return
            }

            do {
                let fetchedTracks = try await service.fetchAllTracks()
                print("✅ SoundCloud: Successfully fetched \(fetchedTracks.count) tracks")
                if !fetchedTracks.isEmpty {
                    print("✅ SoundCloud: First 3 track titles: \(fetchedTracks.prefix(3).map { $0.title })")
                }

                await MainActor.run {
                    // Sort by playback count (most popular first), with fallback to duration for tracks without play count
                    self.tracks = fetchedTracks.sorted { track1, track2 in
                        let count1 = track1.playbackCount ?? 0
                        let count2 = track2.playbackCount ?? 0

                        if count1 == count2 {
                            // If play counts are equal (or both missing), sort by duration
                            return track1.durationInSeconds > track2.durationInSeconds
                        }
                        return count1 > count2
                    }
                    self.isLoading = false
                    print("✅ SoundCloud: UI updated with \(self.tracks.count) tracks (sorted by popularity)")
                    if !self.tracks.isEmpty {
                        print("✅ SoundCloud: Top track: '\(self.tracks[0].title)' with \(self.tracks[0].playbackCount ?? 0) plays")
                    }
                    print("✅ SoundCloud: isLoading now: \(self.isLoading)")
                    print("✅ SoundCloud: tracks.isEmpty: \(self.tracks.isEmpty)")
                }

                // Load artwork for tracks
                for track in fetchedTracks {
                    if Task.isCancelled { break }
                    if let artwork = await service.fetchArtwork(for: track) {
                        await MainActor.run {
                            trackArtwork[track.id] = artwork
                        }
                    }
                }
            } catch {
                // Check if this was a cancellation (not a real error)
                if Task.isCancelled {
                    print("⚠️ SoundCloud: Load task was cancelled")
                    await MainActor.run {
                        self.isLoading = false
                    }
                    return
                }

                // Check if error is requestCancelled
                if let scError = error as? SoundCloudError, scError == .requestCancelled {
                    print("⚠️ SoundCloud: Request was cancelled (not showing error to user)")
                    await MainActor.run {
                        self.isLoading = false
                    }
                    return
                }

                print("❌ SoundCloud: Failed to load tracks: \(error)")
                await MainActor.run {
                    self.isLoading = false
                    if let scError = error as? SoundCloudError {
                        self.errorMessage = scError.localizedDescription
                    } else {
                        self.errorMessage = "Could not load tracks: \(error.localizedDescription)"
                    }
                }
            }
        }
    }
}

struct TrackThumbnailView: View {
    let track: SoundCloudTrack
    let artwork: UIImage?
    let width: CGFloat
    let height: CGFloat
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 8) {
                ZStack {
                    // Artwork or placeholder
                    if let artwork = artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: width, height: height)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(colors: [
                                        Color.orange.opacity(0.4),
                                        Color.orange.opacity(0.2)
                                    ]),
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: width, height: height)
                            .overlay {
                                Image(systemName: "waveform")
                                    .font(.largeTitle)
                                    .foregroundColor(.white.opacity(0.6))
                            }
                    }

                    // Duration overlay
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(formatDuration(track.durationInSeconds))
                                .font(.caption)
                                .fontWeight(.semibold)
                                .foregroundColor(.white)
                                .padding(4)
                                .background(Color.black.opacity(0.6))
                                .cornerRadius(4)
                                .padding(4)
                        }
                    }
                }
                .frame(width: width, height: height)

                // Track title - always 2 lines of space
                Text(track.title)
                    .font(.caption)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(width: width, height: 32, alignment: .top)
            }
        }
        .buttonStyle(PlainButtonStyle())
    }
    
    private func formatDuration(_ duration: TimeInterval) -> String {
        let roundedMinutes = Int(round(duration / 60.0))
        let hours = roundedMinutes / 60
        let minutes = roundedMinutes % 60
        
        if hours > 0 {
            return String(format: "%dh %dm", hours, minutes)
        } else {
            return String(format: "%dm", minutes)
        }
    }
}

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3: // RGB (12-bit)
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6: // RGB (24-bit)
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8: // ARGB (32-bit)
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue:  Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}
