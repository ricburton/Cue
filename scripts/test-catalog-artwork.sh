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
swiftc -swift-version 6 -strict-concurrency=complete -default-isolation MainActor \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -warnings-as-errors \
  Cue/CatalogMediaItem.swift Cue/CatalogArtworkCache.swift \
  scripts/test-catalog-artwork.swift -o build/checks/catalog-artwork
build/checks/catalog-artwork
