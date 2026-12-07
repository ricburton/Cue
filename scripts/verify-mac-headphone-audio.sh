#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/cue-headphone-audio.XXXXXX")"
trap 'rm -rf "$work"' EXIT
xcrun swiftc -parse-as-library -swift-version 5 \
  CueMac/MacHeadphoneAudioPolicy.swift scripts/verify-mac-headphone-audio.swift \
  -o "$work/tests"
"$work/tests"
