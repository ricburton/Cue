#!/usr/bin/env bash
# Exports moment clips from a generated 2-minute tone and checks their length and placement.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
python3 - "$work/mix.wav" <<'PY'
import math, struct, sys, wave
rate = 8000
with wave.open(sys.argv[1], "wb") as out:
    out.setnchannels(1); out.setsampwidth(2); out.setframerate(rate)
    frames = bytearray()
    for n in range(120 * rate):
        t = n / rate
        # Loud only between 60 s and 90 s: a clip at 65 s must start with 5 s of that.
        amplitude = 0.5 if 60 <= t < 90 else 0.02
        frames += struct.pack("<h", int(amplitude * math.sin(2 * math.pi * 440 * t) * 32767))
    out.writeframes(bytes(frames))
PY
cp Cue/MomentClip.swift "$work/"
cat > "$work/main.swift" <<'SWIFT'
import AVFoundation
@MainActor func check(_ condition: Bool, _ message: String) {
    guard condition else { print("FAIL: \(message)"); exit(1) }
    print("ok - \(message)")
}
Task { @MainActor in
    let source = URL(fileURLWithPath: CommandLine.arguments[1])
    let clip = try await MomentClip(source: source, timestamp: 65, title: "Test Mix", label: "the drop").export()
    let duration = try await AVURLAsset(url: clip).load(.duration).seconds
    check(abs(duration - 30) < 0.2, "a clip is 30 seconds (\(duration))")
    check(clip.lastPathComponent == "the drop 1m05s.m4a", "the file is named after the moment and its time")
    let end = try await MomentClip(source: source, timestamp: 118, title: "Test Mix", label: "a/b:c").export()
    let endDuration = try await AVURLAsset(url: end).load(.duration).seconds
    check(abs(endDuration - 30) < 0.2 && !end.lastPathComponent.contains("/"), "a clip near the end still gets 30 s and a safe name")
    print("All moment clip checks passed")
    exit(0)
}
RunLoop.main.run()
SWIFT
xcrun swiftc -swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
  "$work/MomentClip.swift" "$work/main.swift" -o "$work/verify"
"$work/verify" "$work/mix.wav"
