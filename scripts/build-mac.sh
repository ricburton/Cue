#!/usr/bin/env bash
# Build the macOS app (ad-hoc signed) and optionally launch it: ./scripts/build-mac.sh [--run]
#
# xcodebuild can block forever on NSFileCoordinator when the project lives in an
# iCloud-synced ~/Documents, so the Mac target is generated and built from a
# mirror under ~/Library/Developer.
set -euo pipefail

cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null 2>&1 || { echo "error: XcodeGen is required (brew install xcodegen)." >&2; exit 1; }

mirror="${CUE_MAC_SOURCE_MIRROR:-$HOME/Library/Developer/Cue-mac-src}"
derived="${CUE_MAC_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/Cue-mac}"
mkdir -p "$mirror/Cue"
rsync -a --delete CueMac CueMobile Config "$mirror/"
rsync -a project.yml "$mirror/"
if [[ -f Local.xcconfig ]]; then rsync -a Local.xcconfig "$mirror/"; else rm -f "$mirror/Local.xcconfig"; fi
# Shared sources compiled into the Mac target (see project.yml).
rsync -a --delete Cue/Assets.xcassets Cue/Spotify "$mirror/Cue/"
rsync -a Cue/PhotosVideoURLRequest.swift Cue/VideoBookmark.swift "$mirror/Cue/"
rsync -a Cue/MomentsSyncState.swift Cue/MomentsSyncClient.swift Cue/MomentsSyncSettingsView.swift "$mirror/Cue/"
rsync -a Cue/ListeningLog.swift Cue/ListeningStatsView.swift Cue/SoundCheck.swift Cue/TrackIdentifier.swift Cue/CueHandoff.swift Cue/MomentClip.swift Cue/TracklistImport.swift Cue/HighlightsMode.swift "$mirror/Cue/"
rsync -a Cue/CatalogMediaItem.swift Cue/CatalogLocalCopyVerifier.swift Cue/CatalogMediaTransfer.swift "$mirror/Cue/"
mkdir -p "$mirror/Cue/Resources"
rsync -a Cue/Resources/CatalogOriginalFingerprints.json Cue/Resources/InitialMediaCatalog.json "$mirror/Cue/Resources/"
# A stable signing identity keeps Photos/TCC grants across rebuilds; ad-hoc
# signatures change every build and macOS re-prompts for permissions.
cd "$mirror"
xcodegen generate --quiet

identity="-"
if [[ -f Local.xcconfig ]]; then
  team="$(xcodebuild -project Cue.xcodeproj -scheme "Cue Mac" -configuration Debug -showBuildSettings 2>/dev/null | awk '$1 == "DEVELOPMENT_TEAM" { print $3 }')"
  if [[ -n "$team" ]] && security find-identity -v -p codesigning | grep "Apple Development" >/dev/null; then
    identity="Apple Development"
  fi
fi

xcodebuild \
  -project Cue.xcodeproj \
  -scheme "Cue Mac" \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath "$derived" \
  CODE_SIGN_IDENTITY="$identity" CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER= \
  build | grep -E "error:|warning: .*CueMac/|BUILD (SUCCEEDED|FAILED)"

app="$derived/Build/Products/Debug/Cue.app"
[[ -d "$app" ]] || exit 1
echo "Built $app"

if [[ "${1:-}" == "--run" ]]; then
  osascript -e 'quit app id "'"$(defaults read "$app/Contents/Info.plist" CFBundleIdentifier)"'"' 2>/dev/null || true
  sleep 1
  open -g "$app"  # background: never steal focus
fi
