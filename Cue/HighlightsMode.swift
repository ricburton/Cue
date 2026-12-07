//
//  HighlightsMode.swift
//  Cue
//
//  "Highlights": play just your moments. 45 seconds from each heart, then on to the next one;
//  after the last moment it switches itself off and the mix plays on. Players ask
//  `jumpTarget` on each time tick. Shared by the iPhone and Mac apps.
//

import Combine
import Foundation

@MainActor
final class HighlightsMode: ObservableObject {
    static let shared = HighlightsMode()
    /// Tests pass their own; the apps use the shared moments.
    var manager: BookmarkManager?
    private var moments: BookmarkManager { manager ?? .shared }
    /// How long each moment plays.
    static let clipLength: TimeInterval = 45

    /// The mix (canonical ID) in highlights mode, if any.
    @Published private(set) var mixID: String?

    func isOn(for identifier: String) -> Bool {
        mixID == MomentsMediaIdentity.canonicalIdentifier(identifier)
    }

    /// The last playhead seen, to tell normal playback from a seek.
    private var lastTime: TimeInterval?

    /// Turns highlights on for a mix and returns where to start: the moment the playhead is
    /// in (if its 45 s aren't up), else the next one, else the first. Nil without moments.
    func start(identifier: String, at time: TimeInterval) -> TimeInterval? {
        let moments = moments.bookmarks(for: identifier)
        let inProgress = moments.last { $0.timestamp <= time + 0.5 && time < $0.timestamp + Self.clipLength }
        guard let first = inProgress ?? moments.first(where: { $0.timestamp > time }) ?? moments.first else { return nil }
        mixID = MomentsMediaIdentity.canonicalIdentifier(identifier)
        lastTime = nil
        return inProgress != nil ? time : first.timestamp
    }

    func stop() {
        mixID = nil
        lastTime = nil
    }

    /// Stops highlights if they're on for this mix (its player closed or it ended).
    func stop(identifier: String) {
        if isOn(for: identifier) { stop() }
    }

    /// On a tick: where to jump, if this moment's 45 s just ran out during normal playback.
    /// A seek (scrubbing, skipping, Handoff) is left alone: listening carries on from there,
    /// and the next moment it reaches plays its 45 s. After the last moment it turns itself
    /// off and returns nil (the mix plays on).
    func jumpTarget(identifier: String, time: TimeInterval) -> TimeInterval? {
        guard isOn(for: identifier) else { return nil }
        defer { lastTime = time }
        guard let previous = lastTime, time > previous, time - previous < 2.5 else { return nil }
        let moments = moments.bookmarks(for: identifier)
        guard let current = moments.last(where: { $0.timestamp <= time + 0.5 }) else { return nil }
        let end = current.timestamp + Self.clipLength
        // Only when crossing this moment's end, and the next moment doesn't start first.
        guard previous < end, time >= end else { return nil }
        if let next = moments.first(where: { $0.timestamp > current.timestamp + 0.5 }) {
            return next.timestamp > time ? next.timestamp : nil
        }
        stop()
        return nil
    }
}
