#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Compile and run from a copy: iCloud can touch files under ~/Documents mid-build
# ("input file ... was modified during the build").
CUE_CHECK_COPY="$(mktemp -d "${TMPDIR:-/tmp}/cue-check.XXXXXX")"
rsync -a Cue scripts "$CUE_CHECK_COPY/"
cd "$CUE_CHECK_COPY"
CHECK_LOCAL_VIDEO_TEMP="$(mktemp -d "${TMPDIR:-/tmp}/cue-local-copy.XXXXXX")"
trap 'rm -rf "$CHECK_LOCAL_VIDEO_TEMP" "$CUE_CHECK_COPY"' EXIT
xcrun swiftc -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
  Cue/CatalogLocalCopyVerifier.swift scripts/verify-local-video-copy.swift -o "$CHECK_LOCAL_VIDEO_TEMP/verify"
"$CHECK_LOCAL_VIDEO_TEMP/verify"
