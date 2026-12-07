import Foundation

@MainActor func check(_ condition: Bool, _ message: String) {
    guard condition else { print("FAIL: \(message)"); exit(1) }
    print("ok - \(message)")
}

@MainActor func run() {
    let defaults = UserDefaults(suiteName: "cue.verify.listening.\(UUID())")!
    let log = ListeningLog(defaults: defaults)
    let now = Date()
    // Normal playback ticks count.
    for second in stride(from: 0.0, through: 60, by: 0.5) {
        log.observe(mix: "audio_catalog:A", title: "Mix A", position: 100 + second, playing: true, now: now)
    }
    check(abs(log.dailyTotals(last: 1, now: now)[0].seconds - 60) < 0.01, "a minute of ticks counts as a minute")
    // A seek forward, scrubbing back and paused ticks don't count.
    log.observe(mix: "catalog:A", title: "Mix A", position: 2_000, playing: true, now: now)
    log.observe(mix: "catalog:A", title: "Mix A", position: 50, playing: true, now: now)
    log.observe(mix: "catalog:A", title: "Mix A", position: 51, playing: false, now: now)
    log.observe(mix: "catalog:A", title: "Mix A", position: 52, playing: false, now: now)
    check(abs(log.dailyTotals(last: 1, now: now)[0].seconds - 60) < 0.01, "seeks, scrubbing and paused ticks don't count")
    // audio_ and plain catalog IDs are one mix; another mix ranks separately.
    log.observe(mix: "catalog:A", title: "Mix A", position: 53, playing: true, now: now)
    for second in stride(from: 1.0, through: 10, by: 1) {
        log.observe(mix: "photos:B", title: "Mix B", position: second, playing: true, now: now)
    }
    let top = log.topMixes(last: 7, now: now)
    check(top.count == 2 && top[0].key == "catalog:A" && abs(top[0].seconds - 61) < 0.01 && abs(top[1].seconds - 9) < 0.01,
          "mixes rank by time, with audio_/plain catalog IDs merged")
    // Persistence.
    log.save()
    let reloaded = ListeningLog(defaults: defaults)
    check(abs(reloaded.dailyTotals(last: 1, now: now)[0].seconds - 70) < 0.01 && reloaded.topMixes(now: now).first?.title == "Mix A",
          "totals and titles survive a relaunch")
    check(ListeningLog.format(3_600) == "1 h" && ListeningLog.format(5_460) == "1 h 31 min" && ListeningLog.format(59) == "0 min",
          "durations read naturally")
    print("All listening log checks passed")
}

MainActor.assumeIsolated { run() }
