import Foundation

// Drives two production BookmarkManagers ("phone" and "mac") against a live
// loopback moments server, using the production payload/response types.

@MainActor func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { print("FAIL: \(message)"); exit(1) }
    print("ok - \(message)")
}

let environment = ProcessInfo.processInfo.environment
let endpoint = URL(string: environment["CUE_MOMENTS_URL"]!)!.appendingPathComponent("v1/moments/sync")
let token = environment["CUE_MOMENTS_TOKEN"]!
let scratch = URL(fileURLWithPath: environment["CUE_MOMENTS_SCRATCH"]!)

@MainActor func device(_ name: String, legacy: [VideoBookmark]? = nil) -> BookmarkManager {
    let defaults = UserDefaults(suiteName: "cue.verify.\(name).\(UUID().uuidString)")!
    if let legacy { defaults.set(try! JSONEncoder().encode(legacy), forKey: "videoBookmarks") }
    let manager = BookmarkManager(defaults: defaults, directory: scratch.appendingPathComponent(name))
    try! manager.prepareForSync(scope: "verify")
    return manager
}

func post(_ body: Data, to url: URL = endpoint) async throws -> (Int, Data) {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = body
    let (data, response) = try await URLSession.shared.data(for: request)
    return ((response as! HTTPURLResponse).statusCode, data)
}

@MainActor func sync(_ manager: BookmarkManager) async throws {
    let (status, data) = try await post(try JSONEncoder().encode(manager.syncDocument.state))
    guard status == 200 else { throw NSError(domain: "sync", code: status) }
    try manager.applySyncResponse(try JSONDecoder().decode(MomentsSyncResponse.self, from: data))
}

@MainActor func ids(_ manager: BookmarkManager) -> Set<UUID> { Set(manager.bookmarks.map(\.id)) }

@MainActor func run() async throws {
    let legacyMoment = VideoBookmark(videoIdentifier: "photos:ABC", timestamp: 3_600.4,
                                     createdAt: Date(timeIntervalSinceReferenceDate: 780_000_000.123456))
    let phone = device("phone", legacy: [legacyMoment])
    let mac = device("mac")
    check(phone.bookmarks == [legacyMoment], "legacy UserDefaults moments migrate on first launch")

    phone.addBookmark(videoIdentifier: "audio_catalog:mix-7", timestamp: 125.6)
    phone.addBookmark(videoIdentifier: "catalog:mix-7", timestamp: 125.9)
    check(phone.bookmarks(for: "catalog:mix-7").count == 1, "audio_ and plain catalog IDs share one heart per second")
    check(phone.momentCount(for: "audio_catalog:mix-7") == 1 && phone.momentCount(for: "photos:ABC") == 1,
          "cached moment counts match bookmarks(for:)")
    mac.addBookmark(videoIdentifier: "catalog:mix-7", timestamp: 900)
    check(phone.syncDocument.needsSync && mac.syncDocument.needsSync, "local edits are queued for backup")

    try await sync(phone)
    check(!phone.syncDocument.needsSync, "phone state is confirmed by the server")
    try await sync(mac)
    try await sync(phone)
    check(ids(phone) == ids(mac) && phone.bookmarks.count == 3, "phone and mac converge on the union")
    check(!phone.syncDocument.needsSync && !mac.syncDocument.needsSync, "nothing pending after convergence")
    check(phone.syncDocument.acknowledgedRevision == mac.syncDocument.acknowledgedRevision, "both hold the same server revision")
    check(phone.bookmarks.contains(legacyMoment), "Double timestamps and dates survive the JSON round trip exactly")

    // The mac deletes a moment while the phone is offline and keeps its stale copy.
    let shared = mac.bookmarks(for: "catalog:mix-7").first { $0.timestamp == 900 }!
    mac.removeBookmark(shared)
    phone.addBookmark(videoIdentifier: "photos:ABC", timestamp: 10)
    try await sync(mac)
    try await sync(phone)
    try await sync(mac)
    check(!phone.bookmarks.contains(shared) && !mac.bookmarks.contains(shared), "a delete is not revived by a stale device")
    check(ids(phone) == ids(mac) && phone.bookmarks.count == 3, "offline add and remote delete both apply")

    // A restored old copy of the phone (same records, no tombstone) cannot revive it either.
    let restored = device("restored", legacy: [legacyMoment, shared])
    try await sync(restored)
    check(!restored.bookmarks.contains(shared) && ids(restored) == ids(mac), "a restored backup adopts server tombstones")

    // A record that disagrees with the stored copy is refused and changes nothing.
    let original = phone.bookmarks[0]
    let forged = VideoBookmark(id: original.id, videoIdentifier: original.videoIdentifier,
                               timestamp: original.timestamp + 5, createdAt: original.createdAt)
    let (status, _) = try await post(try JSONEncoder().encode(MomentsSyncPayload(bookmarks: [forged])))
    check(status == 409, "conflicting record is rejected with 409")
    try await sync(mac)
    check(mac.bookmarks.contains(original), "stored state is unchanged after a conflict")

    // Persistence: a relaunched device reads its document back from disk.
    let relaunched = BookmarkManager(defaults: UserDefaults(suiteName: "cue.verify.empty.\(UUID())")!,
                                     directory: scratch.appendingPathComponent("mac"))
    check(ids(relaunched) == ids(mac) && !relaunched.syncDocument.needsSync, "relaunch restores confirmed state from disk")
    // Resume positions: the newest save wins, audio_/plain catalog IDs are one mix, local IDs stay local.
    let progressURL = endpoint.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("v1/progress/sync")
    @MainActor func exchange(_ manager: BookmarkManager) async throws -> Int {
        let (status, data) = try await post(try JSONEncoder().encode(manager.syncableProgress), to: progressURL)
        guard status == 200 else { throw NSError(domain: "progress", code: status) }
        return manager.applyRemoteProgress(try JSONDecoder().decode(PlaybackProgressPayload.self, from: data))
    }
    mac.savePlaybackProgress(videoIdentifier: "catalog:mix-7", timestamp: 100)
    mac.savePlaybackProgress(videoIdentifier: "file:/Users/x/Movies/set.mp4", timestamp: 50)
    try await Task.sleep(for: .milliseconds(20))
    phone.savePlaybackProgress(videoIdentifier: "audio_catalog:mix-7", timestamp: 1_234.5)
    phone.savePlaybackProgress(videoIdentifier: "photos:ABC", timestamp: 77)
    check(phone.getPlaybackProgress(videoIdentifier: "catalog:mix-7") == 1_234.5, "audio_ and plain catalog IDs share one resume position")
    check(phone.syncableProgress.entries.keys.sorted() == ["catalog:mix-7"], "only catalog positions are sent")
    _ = try await exchange(mac)
    _ = try await exchange(phone)
    let adopted = try await exchange(mac)
    check(adopted == 1 && mac.getPlaybackProgress(videoIdentifier: "catalog:mix-7") == 1_234.5, "the Mac resumes where the phone stopped")
    check(mac.getPlaybackProgress(videoIdentifier: "file:/Users/x/Movies/set.mp4") == 50, "device-local positions are untouched")
    let phoneAdopted = try await exchange(phone)
    check(phoneAdopted == 0 && phone.getPlaybackProgress(videoIdentifier: "catalog:mix-7") == 1_234.5,
          "an older position never overwrites a newer one")
    // Moment names sync separately from the moments (older app versions keep working).
    let notesURL = progressURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("notes/sync")
    @MainActor func exchangeNotes(_ manager: BookmarkManager) async throws -> Int {
        let (status, data) = try await post(try JSONEncoder().encode(manager.syncableNotes), to: notesURL)
        guard status == 200 else { throw NSError(domain: "notes", code: status) }
        return manager.applyRemoteNotes(try JSONDecoder().decode(MomentNotesPayload.self, from: data))
    }
    let named = phone.bookmarks.first!
    phone.setName("  the Moby drop  ", for: named)
    check(phone.name(for: named) == "the Moby drop", "a moment name is trimmed and stored")
    check(phone.currentNamedMoment(videoIdentifier: named.videoIdentifier, at: named.timestamp + 90) == "the Moby drop",
          "a named moment reads as the track playing after it")
    check(phone.currentNamedMoment(videoIdentifier: named.videoIdentifier, at: named.timestamp - 5) == nil,
          "nothing is playing before the first named moment")
    check(phone.tracklistText(videoIdentifier: named.videoIdentifier, title: "Set")?.hasSuffix(" the Moby drop") == true,
          "the tracklist lists named moments with their times")
    check(phone.trackTarget(videoIdentifier: named.videoIdentifier, from: named.timestamp - 10, forward: true) == named.timestamp
          && phone.trackTarget(videoIdentifier: named.videoIdentifier, from: named.timestamp + 10, forward: false) == named.timestamp,
          "next/previous track jump to moments")
    let again = phone.addBookmark(videoIdentifier: named.videoIdentifier, timestamp: named.timestamp + 0.4)
    check(again?.id == named.id && phone.name(for: named) == "the Moby drop",
          "saving within the same second returns that moment (a Track ID save never renames it)")
    // Synced moments can have fractional times (3600.4): 1.6 s later is always another second.
    let next = phone.addBookmark(videoIdentifier: named.videoIdentifier, timestamp: named.timestamp + 1.6)
    check(next != nil && next?.id != named.id && next.map { phone.name(for: $0) } == .some(nil),
          "a moment a second or more away is new and unnamed")
    if let next { phone.removeBookmark(next) }
    _ = try await exchangeNotes(phone)
    let namesAdopted = try await exchangeNotes(mac)
    check(namesAdopted == 1 && mac.name(for: named) == "the Moby drop", "the Mac shows the name given on the phone")
    try await Task.sleep(for: .milliseconds(20))
    mac.setName("", for: named)
    _ = try await exchangeNotes(mac)
    _ = try await exchangeNotes(phone)
    check(phone.name(for: named) == nil, "clearing a name on one device clears it everywhere")
    // Emoji and pasted control characters: stored so every server accepts the payload.
    phone.setName("drop\there " + String(repeating: "👨‍👩‍👧‍👦", count: 11), for: named)
    let awkward = phone.name(for: named) ?? ""
    check(!awkward.unicodeScalars.contains { $0.value < 32 } && awkward.utf16.count <= 120, "names are cleaned to what servers accept")
    _ = try await exchangeNotes(phone)
    _ = try await exchangeNotes(mac)
    check(mac.name(for: named) == awkward, "an emoji-heavy name syncs instead of blocking all names")

    // Both devices heart the same second offline; the name given on one must not hide behind
    // the other's unnamed duplicate.
    phone.addBookmark(videoIdentifier: "catalog:dup", timestamp: 5_000)
    try await Task.sleep(for: .milliseconds(20))
    if let macMoment = mac.addBookmark(videoIdentifier: "catalog:dup", timestamp: 5_000) { mac.setName("Drop X", for: macMoment) }
    try await sync(phone)
    try await sync(mac)
    try await sync(phone)
    _ = try await exchangeNotes(mac)
    _ = try await exchangeNotes(phone)
    check(phone.currentNamedMoment(videoIdentifier: "catalog:dup", at: 5_010) == "Drop X"
          && mac.currentNamedMoment(videoIdentifier: "catalog:dup", at: 5_010) == "Drop X",
          "a name on one device's duplicate of the same second shows everywhere")

    // A verified local copy (here a Mac file) of a catalog mix saves under the catalog ID.
    MomentsMediaIdentity.setAliases(["file:/Users/x/Movies/mix-7.mp4": "catalog:mix-7"], source: "verify")
    try await Task.sleep(for: .milliseconds(50)) // alias notification hops through main
    mac.addBookmark(videoIdentifier: "file:/Users/x/Movies/mix-7.mp4", timestamp: 2_000)
    check(mac.bookmarks.contains { $0.videoIdentifier == "catalog:mix-7" && $0.timestamp == 2_000 },
          "a moment on a local copy is stored under the shared catalog ID")
    check(mac.bookmarks(for: "file:/Users/x/Movies/mix-7.mp4").count == mac.bookmarks(for: "catalog:mix-7").count,
          "the local copy shows every moment saved on the catalog mix")
    mac.savePlaybackProgress(videoIdentifier: "file:/Users/x/Movies/mix-7.mp4", timestamp: 3_000)
    check(mac.syncableProgress.entries["catalog:mix-7"]?.position == 3_000, "resume on a local copy syncs as the catalog mix")
    try await sync(mac)
    try await sync(phone)
    check(phone.bookmarks(for: "audio_catalog:mix-7").contains { $0.timestamp == 2_000 }, "the phone sees the Mac's local-copy moment")
    // A position saved before the alias was known moves to the catalog key once it is.
    mac.savePlaybackProgress(videoIdentifier: "file:/Users/x/Movies/late.mp4", timestamp: 700)
    MomentsMediaIdentity.setAliases(["file:/Users/x/Movies/mix-7.mp4": "catalog:mix-7",
                                     "file:/Users/x/Movies/late.mp4": "catalog:late"], source: "verify")
    try await Task.sleep(for: .milliseconds(50))
    check(mac.syncableProgress.entries["catalog:late"]?.position == 700,
          "a position saved before its alias arrived is adopted by the catalog mix")
    MomentsMediaIdentity.setAliases([:], source: "verify")

    // Your Listening across devices: each device owns its log; stats sum them.
    let listeningURL = notesURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("listening/sync")
    @MainActor func exchangeListening(_ log: ListeningLog) async throws {
        let (status, data) = try await post(try JSONEncoder().encode(log.syncPayload()), to: listeningURL)
        guard status == 200 else { throw NSError(domain: "listening", code: status) }
        log.applyRemote(try JSONDecoder().decode(ListeningPayload.self, from: data))
    }
    let macLog = ListeningLog(defaults: UserDefaults(suiteName: "verify-listening-mac-\(UUID())")!)
    let phoneLog = ListeningLog(defaults: UserDefaults(suiteName: "verify-listening-phone-\(UUID())")!)
    check(macLog.syncPayload().devices.isEmpty, "a device that hasn't listened doesn't take a slot on the server")
    for second in 0...600 { macLog.observe(mix: "catalog:mix-7", title: "Mix Seven", position: Double(second), playing: true) }
    for second in 0...300 { phoneLog.observe(mix: "audio_catalog:mix-7", title: "Mix Seven", position: Double(second), playing: true) }
    try await exchangeListening(macLog)
    try await exchangeListening(phoneLog)
    try await exchangeListening(macLog)
    let week = { (log: ListeningLog) in log.dailyTotals(last: 7).reduce(0) { $0 + $1.seconds } }
    check(week(phoneLog) == 900 && week(macLog) == 900, "both devices show listening from every device")
    check(macLog.topMixes(last: 7).first?.seconds == 900, "the same mix on two devices adds up")
    for second in 300...420 { phoneLog.observe(mix: "catalog:mix-7", title: "Mix Seven", position: Double(second), playing: true) }
    try await exchangeListening(phoneLog)
    try await exchangeListening(phoneLog)
    try await exchangeListening(macLog)
    check(week(macLog) == 1_020 && week(phoneLog) == 1_020, "a newer log replaces that device's older one without double counting")
    // Reinstall: the Keychain keeps the device ID but the log starts empty. Its history
    // comes back from the server instead of being replaced by the empty log.
    let reinstalledDefaults = UserDefaults(suiteName: "verify-listening-reinstall-\(UUID())")!
    reinstalledDefaults.set(macLog.deviceID, forKey: "listeningDeviceID")
    let reinstalled = ListeningLog(defaults: reinstalledDefaults)
    try await exchangeListening(reinstalled)
    for second in 0...60 { reinstalled.observe(mix: "catalog:mix-7", title: "Mix Seven", position: Double(second), playing: true) }
    try await exchangeListening(reinstalled)
    try await exchangeListening(phoneLog)
    check(week(reinstalled) == 1_080 && week(phoneLog) == 1_080,
          "a reinstalled device gets its history back and adds to it instead of wiping it")
    let wholeSeconds = phoneLog.syncPayload().devices.values.flatMap { $0.days.values.flatMap(\.values) }
    check(wholeSeconds.allSatisfy { $0 == $0.rounded() && $0 <= 86_400 }, "listening is sent in whole seconds within a day")
    print("All moments sync checks passed")
}

Task { @MainActor in
    do { try await run(); exit(0) } catch { print("FAIL: \(error)"); exit(1) }
}
RunLoop.main.run()
