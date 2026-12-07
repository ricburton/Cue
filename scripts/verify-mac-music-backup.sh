#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
build=$(mktemp -d "${TMPDIR:-/tmp}/cue-music-backup.XXXXXX")
trap 'rm -rf "$build"' EXIT
swiftc -parse-as-library CueMac/MacMusicBackupStore.swift scripts/verify-mac-music-backup.swift -o "$build/check"
"$build/check"
