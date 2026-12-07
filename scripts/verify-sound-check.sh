#!/usr/bin/env bash
# Checks SoundCheck's loudness measurement against generated tones of known level.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
python3 - "$work" <<'PY'
import math, struct, sys, wave
def tone(path, seconds, amplitude, silent=lambda t: False):
    rate = 8000
    with wave.open(path, "wb") as out:
        out.setnchannels(1); out.setsampwidth(2); out.setframerate(rate)
        frames = bytearray()
        for n in range(int(seconds * rate)):
            t = n / rate
            value = 0 if silent(t) else amplitude * math.sin(2 * math.pi * 440 * t)
            frames += struct.pack("<h", int(value * 32767))
        out.writeframes(bytes(frames))
d = sys.argv[1]
tone(f"{d}/loud.wav", 120, 0.5)
tone(f"{d}/quiet.wav", 120, 0.05)
# Silence from 40–70 s: windows there are skipped.
tone(f"{d}/gappy.wav", 120, 0.5, silent=lambda t: 40 <= t < 70)
tone(f"{d}/short.wav", 30, 0.5)
PY
# Copies: swiftc rejects inputs that iCloud touches during the build.
cp Cue/SoundCheck.swift "$work/"
cp scripts/verify-sound-check.swift "$work/main.swift"
cat > "$work/Identity.swift" <<'SWIFT'
nonisolated enum MomentsMediaIdentity { static func canonicalIdentifier(_ id: String) -> String { id } }
SWIFT
xcrun swiftc -swift-version 6 -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
  "$work/SoundCheck.swift" "$work/Identity.swift" "$work/main.swift" -o "$work/verify"
"$work/verify" "$work"
