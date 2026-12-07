#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
VERIFY_MEDIA_INVENTORY_TEMP="$(mktemp -d "${TMPDIR:-/tmp}/cue-inventory.XXXXXX")"
trap 'rm -rf "$VERIFY_MEDIA_INVENTORY_TEMP"' EXIT
# Compile from copies: iCloud can touch files under ~/Documents mid-build.
mkdir -p "$VERIFY_MEDIA_INVENTORY_TEMP/src"
cp Cue/CatalogMediaItem.swift Cue/CatalogLocalCopyVerifier.swift Cue/CatalogLocalVideos.swift Cue/PhotosVideoURLRequest.swift Cue/MomentsSyncState.swift Cue/CatalogMediaTransfer.swift scripts/verify-media-inventory.swift "$VERIFY_MEDIA_INVENTORY_TEMP/src/"
xcrun swiftc -swift-version 5 -default-isolation MainActor -D CATALOG_TRANSFER_TESTING \
  "$VERIFY_MEDIA_INVENTORY_TEMP/src/CatalogMediaItem.swift" "$VERIFY_MEDIA_INVENTORY_TEMP/src/CatalogLocalCopyVerifier.swift" "$VERIFY_MEDIA_INVENTORY_TEMP/src/CatalogLocalVideos.swift" "$VERIFY_MEDIA_INVENTORY_TEMP/src/PhotosVideoURLRequest.swift" "$VERIFY_MEDIA_INVENTORY_TEMP/src/MomentsSyncState.swift" "$VERIFY_MEDIA_INVENTORY_TEMP/src/CatalogMediaTransfer.swift" "$VERIFY_MEDIA_INVENTORY_TEMP/src/verify-media-inventory.swift" \
  -o "$VERIFY_MEDIA_INVENTORY_TEMP/driver"
"$VERIFY_MEDIA_INVENTORY_TEMP/driver"
