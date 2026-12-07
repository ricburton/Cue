//
//  CueHandoff.swift
//  Cue
//
//  Handoff between the Mac and iPhone: while a catalog mix plays on one, the other offers
//  "Cue" in its Dock / App Switcher and continues the same mix at the same point. Only
//  catalog mixes (`catalog:<id>`) travel: both devices know them by the same ID. The
//  position is filled in when the system asks (`userActivityWillSave`), so it's current
//  without re-publishing every tick. Shared by both apps; both declare the activity type
//  in NSUserActivityTypes.
//

import Foundation
import os
import OSLog

nonisolated private let handoffLog = Logger(subsystem: "Cue", category: "Handoff")

@MainActor
final class CueHandoff: NSObject, NSUserActivityDelegate {
    static let shared = CueHandoff()
    nonisolated static let activityType = "Explore.Cue.listening"

    private var activity: NSUserActivity?
    private var catalogID: String?
    private var lastPosition: TimeInterval = -1
    /// What the system reads when it saves the activity. A lock, not the main actor: the
    /// delegate call arrives on a private queue, and hopping to main from there can block
    /// against `needsSave`/`invalidate` on the main thread.
    private let snapshot = OSAllocatedUnfairLock<(id: String, position: TimeInterval)?>(initialState: nil)

    /// Catalog mixes open in a full player right now (they seek on an incoming Handoff
    /// instead of being reopened).
    private(set) var openPlayers: Set<String> = []

    func playerOpened(_ identifier: String) { openPlayers.insert(MomentsMediaIdentity.canonicalIdentifier(identifier)) }
    func playerClosed(_ identifier: String) { openPlayers.remove(MomentsMediaIdentity.canonicalIdentifier(identifier)) }

    /// Called by players on their time ticks while a mix is open (playing or paused: pausing
    /// on the Mac and picking up the iPhone is the usual case). Only catalog mixes (directly
    /// or through a verified local-copy alias) are advertised; anything else ends the offer.
    func update(identifier: String, title: String, position: TimeInterval) {
        let canonical = MomentsMediaIdentity.canonicalIdentifier(identifier)
        guard canonical.hasPrefix("catalog:") else { stop(); return }
        snapshot.withLock { $0 = (canonical, position) }
        if catalogID == canonical, let activity {
            // Every second of movement (or a seek while paused): the save itself is lazy.
            let moved = abs(position - lastPosition)
            if moved >= 1 {
                lastPosition = position
                activity.needsSave = true
                // Re-advertise only after a seek, not every second of playback.
                if moved > 3 { activity.becomeCurrent() }
            }
            return
        }
        activity?.invalidate()
        let activity = NSUserActivity(activityType: Self.activityType)
        activity.title = title
        activity.isEligibleForHandoff = true
        activity.delegate = self
        activity.userInfo = ["catalogID": canonical, "position": position]
        activity.becomeCurrent()
        self.activity = activity
        catalogID = canonical
        lastPosition = position
        handoffLog.info("Advertising \(canonical, privacy: .public) for Handoff")
    }

    /// The mix was closed or stopped. With an identifier, only if it's the one advertised.
    func stop(identifier: String? = nil) {
        if let identifier, MomentsMediaIdentity.canonicalIdentifier(identifier) != catalogID { return }
        guard activity != nil else { return }
        activity?.invalidate()
        activity = nil
        catalogID = nil
        snapshot.withLock { $0 = nil }
    }

    nonisolated func userActivityWillSave(_ userActivity: NSUserActivity) {
        guard let current = snapshot.withLock({ $0 }) else { return }
        userActivity.addUserInfoEntries(from: ["catalogID": current.id, "position": current.position])
    }

    /// The mix and position from an incoming Handoff, if it's one of ours.
    nonisolated static func destination(of activity: NSUserActivity) -> (catalogID: String, position: TimeInterval)? {
        guard activity.activityType == activityType,
              let id = activity.userInfo?["catalogID"] as? String, id.hasPrefix("catalog:") else { return nil }
        let position = activity.userInfo?["position"] as? TimeInterval ?? 0
        handoffLog.info("Continuing \(id, privacy: .public) at \(position, format: .fixed(precision: 0)) s")
        return (id, position.isFinite ? max(position, 0) : 0)
    }
}

extension Notification.Name {
    /// An incoming Handoff for a mix that's already open: userInfo `libraryID`, `time`.
    nonisolated static let cueHandoffSeek = Notification.Name("CueHandoffSeek")
}
