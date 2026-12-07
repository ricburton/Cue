#!/usr/bin/env bash
# ListeningLog counting rules (what "Your Listening" shows), with the production type.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/cue-listening.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp Cue/ListeningLog.swift Cue/MomentsSyncState.swift "$work/"
cp scripts/verify-listening-log.swift "$work/main.swift"
xcrun swiftc -swift-version 5 -default-isolation MainActor "$work/ListeningLog.swift" "$work/MomentsSyncState.swift" "$work/main.swift" -o "$work/driver"
"$work/driver"
