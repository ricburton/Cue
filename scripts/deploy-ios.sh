#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

step() { printf '\n\033[1;36m> %s\033[0m\n' "$*"; }
fail() { printf '\n\033[1;31merror: %s\033[0m\n' "$*" >&2; exit 1; }

DEVICE_ID="${1:-${DEVICE_ID:-}}"
if [[ -z "$DEVICE_ID" ]]; then
  devices=($(xcrun devicectl list devices 2>/dev/null | awk '$4 == "connected" || $4 == "available" {print $3}'))
  [[ ${#devices[@]} -eq 1 ]] || fail "Pass a device identifier: $0 <DEVICE_ID>"
  DEVICE_ID="${devices[0]}"
fi

[[ -f Local.xcconfig ]] || fail "Missing Local.xcconfig (copy Local.xcconfig.example and configure it)."

step "Generating the Xcode project"
./scripts/generate.sh

# Build outside ~/Documents: files there carry extended attributes that
# codesign rejects ("resource fork, Finder information, or similar detritus").
DERIVED_DATA="${CUE_DEVICE_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/Cue-device}"

step "Building and signing Cue Test for device $DEVICE_ID"
rm -rf "$DERIVED_DATA"
xcodebuild \
  -project Cue.xcodeproj \
  -scheme "Cue Test" \
  -configuration Debug \
  -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates \
  -derivedDataPath "$DERIVED_DATA" \
  build

APP_PATH="$DERIVED_DATA/Build/Products/Debug-iphoneos/Cue.app"
[[ -d "$APP_PATH" ]] || fail "Built app not found at $APP_PATH"

step "Installing Cue Test"
xcrun devicectl device install app --device "$DEVICE_ID" "$APP_PATH"

printf '\n\033[1;32mInstalled Cue Test on %s.\033[0m\n' "$DEVICE_ID"
