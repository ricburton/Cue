#!/usr/bin/env bash
# Parses real-world tracklist formats and imports them as named moments.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# Copies: swiftc rejects inputs that iCloud touches during the build.
cp Cue/TracklistImport.swift Cue/HighlightsMode.swift Cue/VideoBookmark.swift Cue/MomentsSyncState.swift "$work/"
cp scripts/verify-tracklist-import.swift "$work/main.swift"
xcrun swiftc -swift-version 5 -default-isolation MainActor \
  "$work/TracklistImport.swift" "$work/HighlightsMode.swift" "$work/VideoBookmark.swift" "$work/MomentsSyncState.swift" "$work/main.swift" -o "$work/verify"
"$work/verify"
