#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d /tmp/cue-spotify-check.XXXXXX)"
trap 'rm -rf "$work"' EXIT
cp Cue/Spotify/SpotifyModels.swift Cue/Spotify/SpotifyService.swift Cue/Spotify/SpotifyEmbeddedPlayer.swift scripts/spotify/verify.swift "$work/"
xcrun swiftc -parse-as-library -o "$work/verify" "$work/SpotifyModels.swift" "$work/SpotifyService.swift" "$work/SpotifyEmbeddedPlayer.swift" "$work/verify.swift"
"$work/verify"
"$work/verify" --player-document > "$work/player.html"
node scripts/spotify/verify-player.js "$work/player.html"
