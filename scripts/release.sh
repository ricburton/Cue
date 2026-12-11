#!/usr/bin/env bash
# Archive the Release build and upload it to App Store Connect for TestFlight.
#
#   ./scripts/release.sh                 # build number = UTC timestamp
#   BUILD_NUMBER=42 ./scripts/release.sh # explicit build number
#
# Authentication, in order of preference:
#   1. App Store Connect API key (headless: SSH, CI, remote sessions). Put these
#      in Local.release.env (gitignored) or the environment:
#        ASC_KEY_ID=ABC123DEFG
#        ASC_ISSUER_ID=00000000-0000-0000-0000-000000000000
#        ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_ABC123DEFG.p8
#   2. The Apple ID signed into Xcode > Settings > Accounts.
set -euo pipefail

cd "$(dirname "$0")/.."

step() { printf '\n\033[1;36m> %s\033[0m\n' "$*"; }
fail() { printf '\n\033[1;31merror: %s\033[0m\n' "$*" >&2; exit 1; }

[[ -f Local.xcconfig ]] || fail "Missing Local.xcconfig (copy Local.xcconfig.example and configure it)."
TEAM_ID="$(sed -nE 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*([^[:space:]]+).*/\1/p' Local.xcconfig | tail -1)"
[[ -n "$TEAM_ID" && "$TEAM_ID" != "YOUR_TEAM_ID" ]] || fail "Set DEVELOPMENT_TEAM in Local.xcconfig."

# shellcheck disable=SC1091
[[ -f Local.release.env ]] && source Local.release.env

AUTH_ARGS=()
if [[ -n "${ASC_KEY_ID:-}" ]]; then
  [[ -n "${ASC_ISSUER_ID:-}" ]] || fail "ASC_KEY_ID is set but ASC_ISSUER_ID is not."
  ASC_KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"
  ASC_KEY_PATH="${ASC_KEY_PATH/#\~/$HOME}"
  [[ -f "$ASC_KEY_PATH" ]] || fail "App Store Connect key not found at $ASC_KEY_PATH"
  AUTH_ARGS=(
    -authenticationKeyPath "$ASC_KEY_PATH"
    -authenticationKeyID "$ASC_KEY_ID"
    -authenticationKeyIssuerID "$ASC_ISSUER_ID"
  )
fi

# Every upload needs a build number App Store Connect has not seen for this
# version. A UTC timestamp always increases and needs no repo changes.
BUILD_NUMBER="${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}"

# Build outside ~/Documents: files there carry extended attributes that
# codesign rejects ("resource fork, Finder information, or similar detritus").
WORK="${CUE_RELEASE_DIR:-$HOME/Library/Developer/Xcode/DerivedData/Cue-release}"
ARCHIVE="$WORK/Cue.xcarchive"

step "Generating the Xcode project"
./scripts/generate.sh

step "Archiving Cue (build $BUILD_NUMBER)"
rm -rf "$WORK"
mkdir -p "$WORK"
xcodebuild \
  -project Cue.xcodeproj \
  -scheme "${CUE_RELEASE_SCHEME:-Cue Music}" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$WORK/DerivedData" \
  -archivePath "$ARCHIVE" \
  -allowProvisioningUpdates \
  ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"} \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  archive

cat > "$WORK/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>destination</key><string>upload</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>method</key><string>app-store-connect</string>
  <key>signingStyle</key><string>automatic</string>
  <key>stripSwiftSymbols</key><true/>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>uploadSymbols</key><true/>
</dict></plist>
EOF

step "Uploading build $BUILD_NUMBER to App Store Connect"
xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE" \
  -exportPath "$WORK/export" \
  -exportOptionsPlist "$WORK/ExportOptions.plist" \
  -allowProvisioningUpdates \
  ${AUTH_ARGS[@]+"${AUTH_ARGS[@]}"}

VERSION="$(/usr/libexec/PlistBuddy -c 'Print ApplicationProperties:CFBundleShortVersionString' "$ARCHIVE/Info.plist")"
printf '\n\033[1;32mUploaded Cue %s (%s). TestFlight lists it once processing finishes (~5-15 min).\033[0m\n' "$VERSION" "$BUILD_NUMBER"
