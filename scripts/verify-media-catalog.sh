#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/checks
swiftc Cue/CatalogMediaItem.swift scripts/verify-media-catalog.swift -o build/checks/media-catalog
build/checks/media-catalog
