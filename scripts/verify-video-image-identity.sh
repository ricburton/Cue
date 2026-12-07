#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Compile and run from a copy: iCloud can touch files under ~/Documents mid-build
# ("input file ... was modified during the build").
CUE_CHECK_COPY="$(mktemp -d "${TMPDIR:-/tmp}/cue-check.XXXXXX")"
rsync -a Cue scripts "$CUE_CHECK_COPY/"
cd "$CUE_CHECK_COPY"
trap 'rm -rf "$CUE_CHECK_COPY"' EXIT
mkdir -p build/checks
swiftc Cue/CatalogMediaItem.swift Cue/VideoImageSource.swift scripts/verify-video-image-identity.swift -o build/checks/video-image-identity
build/checks/video-image-identity
