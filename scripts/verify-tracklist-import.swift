import Foundation

@MainActor func check(_ condition: Bool, _ message: String) {
    guard condition else { print("FAIL: \(message)"); exit(1) }
    print("ok - \(message)")
}

let youtube = """
Tracklist:
00:00 Intro
03:15 Bicep - Glue
1. 07:40 Fred again.. – Delilah (pull me out of this)
[12:05] Four Tet | Baby
(1:02:03) Moby - Porcelain (Le Youth Remix)
#12 1:15:00 Closing – ID
Follow me on Instagram!
99:99 not a time
2:59:59 past the end
"""
Task { @MainActor in
    let entries = TracklistImport.parse(youtube, duration: 2 * 3_600)
    check(entries.map(\.time) == [0, 195, 460, 725, 3_723, 4_500], "timestamps in every common format (\(entries.map(\.time)))")
    check(entries.map(\.name) == ["Intro", "Bicep - Glue", "Fred again.. – Delilah (pull me out of this)", "Four Tet | Baby",
                                   "Moby - Porcelain (Le Youth Remix)", "Closing – ID"], "names without numbering or brackets (\(entries.map(\.name)))")
    check(TracklistImport.parse("25:00 A\n25:00 B\n01:00 C").map(\.name) == ["C", "A"], "sorted, one per second")
    check(TracklistImport.parse("Artist - Title 04:20").first == .init(time: 260, name: "Artist - Title"), "a time at the end of the line")
    check(TracklistImport.parse("no times here\n\n12:00").isEmpty, "lines without a name or time are skipped")
    check(TracklistImport.parse("01:02:03 - 01:05:00 Track").first?.name == "Track", "a time range keeps only the track name")
    check(TracklistImport.parse("Live 2024-05-12, doors 12:00 AM\n00:00 Intro").map(\.name) == ["Intro"], "clock times (AM/PM) are not tracks")
    check(TracklistImport.parse("1. A - B 3:45\n2. C - D 6:10\n3. E - F 4:02").isEmpty, "a list of track lengths is not imported as positions")
    check(TracklistImport.parse("▶ 06:00 Artist − Title @\n7:00 X  Y").map(\.name) == ["Artist − Title", "X Y"], "stray symbols and spacing are cleaned")
    let defaults = UserDefaults(suiteName: "verify-tracklist-\(UUID())")!
    let manager = BookmarkManager(defaults: defaults, directory: FileManager.default.temporaryDirectory.appendingPathComponent("verify-tracklist-\(UUID())"))
    manager.addBookmark(videoIdentifier: "catalog:mix", timestamp: 195)
    if let existing = manager.bookmarks(for: "catalog:mix").first { manager.setName("my own name", for: existing) }
    let changed = TracklistImport.apply(entries, to: "catalog:mix", in: manager)
    let names = manager.bookmarks(for: "catalog:mix").compactMap { manager.name(for: $0) }
    check(changed == 5 && names.count == 6, "every track becomes a named moment (\(changed) changed, \(names.count) named)")
    check(names.contains("my own name") && !names.contains("Bicep - Glue"), "a name you gave a moment is kept")
    check(manager.tracklistText(videoIdentifier: "catalog:mix", title: "Mix")?.contains("1:02:03 Moby - Porcelain (Le Youth Remix)") == true,
          "the imported tracklist shares back out in the same format")
    // A long paste on a big library: one save, not one per track.
    let bigDefaults = UserDefaults(suiteName: "verify-tracklist-big-\(UUID())")!
    let big = BookmarkManager(defaults: bigDefaults, directory: FileManager.default.temporaryDirectory.appendingPathComponent("verify-tracklist-big-\(UUID())"))
    for index in 0..<1_500 { big.addBookmark(videoIdentifier: "catalog:other-\(index % 30)", timestamp: Double(index * 7)) }
    let longPaste = (0..<300).map { (index: Int) -> String in
        let seconds: Int = index * 20
        return String(format: "%d:%02d:%02d Track %d", seconds / 3600, (seconds % 3600) / 60, seconds % 60, index)
    }.joined(separator: "\n")
    let started = Date()
    let imported = TracklistImport.apply(TracklistImport.parse(longPaste), to: "catalog:long", in: big)
    let elapsed = Date().timeIntervalSince(started)
    check(imported == 300 && elapsed < 0.5, "300 tracks on a 1,500-moment library import at once (\(String(format: "%.2f", elapsed)) s)")
    // Highlights: 45 s of each moment, then the next; off after the last. Simulated ticks.
    let highlights = HighlightsMode()
    highlights.manager = manager
    @MainActor func play(_ id: String, from start: TimeInterval, to end: TimeInterval) -> TimeInterval? {
        var time = start
        while time <= end {
            if let jump = highlights.jumpTarget(identifier: id, time: time) { return jump }
            time += 1
        }
        return nil
    }
    let start = highlights.start(identifier: "catalog:mix", at: 100)
    check(start == 195, "highlights start at the next moment (\(start ?? -1))")
    check(play("catalog:mix", from: 195, to: 239) == nil, "a moment plays for 45 s")
    check(play("catalog:mix", from: 239, to: 245) == 460, "then jumps to the next moment")
    check(highlights.jumpTarget(identifier: "catalog:mix", time: 100) == nil && play("catalog:mix", from: 101, to: 190) == nil,
          "a seek back (between moments) is left alone")
    check(play("audio_catalog:mix", from: 460, to: 510) == 725, "any ID form of the mix works")
    check(play("catalog:other", from: 725, to: 780) == nil, "other mixes play normally")
    check(highlights.start(identifier: "catalog:mix", at: 470) == 470, "starting inside a moment keeps playing it")
    _ = play("catalog:mix", from: 4_500, to: 4_550)
    check(!highlights.isOn(for: "catalog:mix"), "after the last moment highlights switch off and the mix plays on")
    print("All tracklist import checks passed")
    exit(0)
}
RunLoop.main.run()
