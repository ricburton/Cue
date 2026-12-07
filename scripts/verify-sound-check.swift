import Foundation

// Tones of known level: a sine of amplitude A has RMS A/√2.
@MainActor func check(_ condition: Bool, _ message: String) {
    guard condition else { print("FAIL: \(message)"); exit(1) }
    print("ok - \(message)")
}

Task { @MainActor in
    let directory = URL(fileURLWithPath: CommandLine.arguments[1])
    let loud = await SoundCheck.measure(url: directory.appendingPathComponent("loud.wav"))
    let quiet = await SoundCheck.measure(url: directory.appendingPathComponent("quiet.wav"))
    let gappy = await SoundCheck.measure(url: directory.appendingPathComponent("gappy.wav"))
    print("loud \(loud ?? .nan) dB, quiet \(quiet ?? .nan) dB, gappy \(gappy ?? .nan) dB")
    check(loud.map { abs($0 - -9.03) < 0.3 } == true, "a 0.5-amplitude sine measures about −9 dBFS")
    check(quiet.map { abs($0 - -29.03) < 0.3 } == true, "a 0.05-amplitude sine measures about −29 dBFS")
    check(gappy.map { abs($0 - -9.03) < 0.5 } == true, "silent stretches don't pull a set's level down")
    check(abs(SoundCheck.volume(forLevel: -9.03) - 0.448) < 0.01, "a loud mix is turned down to the target")
    check(SoundCheck.volume(forLevel: -29) == 1, "a quiet mix is never boosted")
    check(abs(SoundCheck.volume(forLevel: 0) - 0.355) < 0.01, "the cut is capped at 9 dB")
    let short = await SoundCheck.measure(url: directory.appendingPathComponent("short.wav"))
    check(short == nil, "clips under a minute aren't measured")
    let shortID = "verify-short-\(UUID())"
    let prepared = await SoundCheck.prepare(identifier: shortID, url: directory.appendingPathComponent("short.wav"))
    check(prepared == nil && SoundCheck.level(for: shortID) != nil && SoundCheck.volume(for: shortID) == 1,
          "a file that can't be measured is remembered (not decoded again) and plays at full volume")
    let loudID = "verify-loud-\(UUID())"
    let loudVolume = await SoundCheck.prepare(identifier: loudID, url: directory.appendingPathComponent("loud.wav"))
    check(loudVolume.map { abs($0 - 0.448) < 0.02 } == true && abs(SoundCheck.volume(for: loudID) - 0.448) < 0.02,
          "a measured mix keeps its volume for next time")
    print("All sound check checks passed")
    exit(0)
}
RunLoop.main.run()
