#!/usr/bin/env bash
# Run against a Simulator chosen by UDID. Taps only the Videos tab.
set -euo pipefail
cd "$(dirname "$0")/.."
device="${1:?Usage: verify-catalog-video-ui.sh SIMULATOR_UDID}"
mirror="${CUE_SOURCE_MIRROR:-$HOME/Library/Developer/Cue-src}"
derived="${CUE_SIM_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/Cue-simulator}"
./scripts/build.sh --signed
mkdir -p "$mirror/CatalogUITest"
cp scripts/catalog-video-ui/CatalogAcceptance.yml "$mirror/"
cp scripts/catalog-video-ui/CatalogUITest.swift "$mirror/CatalogUITest/"
catalog_url="$(plutil -extract CueCatalogURL raw "$derived/Build/Products/Debug-iphonesimulator/Cue.app/Info.plist")"
curl --fail --silent --show-error --location --max-time 30 "$catalog_url" > "$mirror/CatalogUITest/Pub.json"
cd "$mirror"
xcodegen generate --spec CatalogAcceptance.yml --quiet
xcodebuild -project CatalogAcceptance.xcodeproj -scheme CatalogAcceptance \
  -destination "id=$device" -derivedDataPath "$derived" -parallel-testing-enabled NO \
  CODE_SIGN_IDENTITY=- test
