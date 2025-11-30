//
//  AudioScrubberView.swift
//  Cue
//
//  Large audio scrubber with bookmark hearts
//

import SwiftUI

struct AudioScrubberView: View {
    @Binding var currentTime: TimeInterval
    let duration: TimeInterval
    @Binding var isDragging: Bool
    let bookmarks: [VideoBookmark]
    let onSeek: (TimeInterval) -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void
    
    @State private var longPressedBookmarkId: UUID?
    
    var body: some View {
        VStack(spacing: 16) {
            // Hearts for bookmarks
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    ForEach(bookmarks) { bookmark in
                        let position = heartPosition(for: bookmark, in: geometry)
                        
                        Button(action: {
                            if longPressedBookmarkId == bookmark.id {
                                withAnimation {
                                    longPressedBookmarkId = nil
                                }
                            } else {
                                onSeek(bookmark.timestamp)
                            }
                        }) {
                            ZStack {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 28))
                                    .foregroundStyle(
                                        LinearGradient(
                                            gradient: Gradient(colors: [
                                                Color.red.opacity(0.9),
                                                Color.pink.opacity(0.8)
                                            ]),
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .shadow(color: .red.opacity(0.4), radius: 6, x: 0, y: 2)
                                
                                if longPressedBookmarkId == bookmark.id {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 18))
                                        .foregroundColor(.white)
                                        .background(
                                            Circle()
                                                .fill(Color.red)
                                                .frame(width: 22, height: 22)
                                        )
                                        .offset(x: 14, y: -14)
                                        .onTapGesture {
                                            withAnimation {
                                                longPressedBookmarkId = nil
                                            }
                                            onDeleteBookmark(bookmark)
                                        }
                                }
                            }
                        }
                        .onLongPressGesture(minimumDuration: 0.5) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                longPressedBookmarkId = bookmark.id
                            }
                        }
                        .offset(x: position, y: 0)
                    }
                }
            }
            .frame(height: 50)
            
            // Large scrubber
            VStack(spacing: 12) {
                // Time labels
                HStack {
                    Text(formatTime(currentTime))
                        .font(.system(size: 16, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.9))
                    
                    Spacer()
                    
                    Text(formatTime(duration))
                        .font(.system(size: 16, weight: .medium, design: .monospaced))
                        .foregroundColor(.white.opacity(0.9))
                }
                
                // Scrubber track
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        // Background track
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.white.opacity(0.2))
                            .frame(height: 12)
                        
                        // Progress track
                        RoundedRectangle(cornerRadius: 6)
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(colors: [
                                        Color.orange.opacity(0.9),
                                        Color.orange.opacity(0.7)
                                    ]),
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: duration > 0 ? geometry.size.width * CGFloat(currentTime / duration) : 0, height: 12)
                            .animation(isDragging ? nil : .easeOut(duration: 0.2), value: currentTime)
                        
                        // Thumb
                        Circle()
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(colors: [
                                        Color.white,
                                        Color.white.opacity(0.9)
                                    ]),
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 32, height: 32)
                            .shadow(color: .black.opacity(0.3), radius: 6, x: 0, y: 2)
                            .offset(x: duration > 0 ? geometry.size.width * CGFloat(currentTime / duration) - 16 : -16)
                            .animation(isDragging ? nil : .easeOut(duration: 0.2), value: currentTime)
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        isDragging = true
                                        let newValue = max(0, min(1, Double(value.location.x / geometry.size.width)))
                                        currentTime = newValue * duration
                                    }
                                    .onEnded { value in
                                        let newValue = max(0, min(1, Double(value.location.x / geometry.size.width)))
                                        currentTime = newValue * duration
                                        onSeek(currentTime)
                                        isDragging = false  // Reset so time observer can update again
                                    }
                            )
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        let newValue = max(0, min(1, Double(location.x / geometry.size.width)))
                        currentTime = newValue * duration
                        onSeek(currentTime)
                    }
                }
                .frame(height: 44)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .opacity(0.6)
            )
        }
    }
    
    private func heartPosition(for bookmark: VideoBookmark, in geometry: GeometryProxy) -> CGFloat {
        let progress = bookmark.timestamp / duration
        return geometry.size.width * CGFloat(progress)
    }
    
    private func formatTime(_ time: TimeInterval) -> String {
        let totalSeconds = Int(time)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }
}