//
//  VideoPlayerView+Helpers.swift
//  Cue
//
//  Helper functions and utilities for VideoPlayerView
//

import Foundation

extension VideoPlayerExpandedView {
    /// Format a duration in seconds to a human-readable string (e.g., "1:23:45" or "23:45")
    func formatDuration(_ duration: TimeInterval) -> String {
        guard duration.isFinite && duration >= 0 else { return "0:00" }

        let totalSeconds = Int(duration)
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

extension VideoPlayerDetailView {
    /// Format a duration in seconds to a human-readable string (e.g., "1:23:45" or "23:45")
    func formatDuration(_ duration: TimeInterval) -> String {
        guard duration.isFinite && duration >= 0 else { return "0:00" }

        let totalSeconds = Int(duration)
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
