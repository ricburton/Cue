#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
command -v xcodegen >/dev/null 2>&1 || { echo "error: XcodeGen is required (brew install xcodegen)." >&2; exit 1; }

# xcodebuild can block forever in NSFileCoordinator when the project sits in an
# iCloud-synced ~/Documents, so generate and build from a mirror under ~/Library.
mirror="${CUE_SOURCE_MIRROR:-$HOME/Library/Developer/Cue-src}"
derived="${CUE_SIM_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/Cue-simulator}"
mkdir -p "$mirror"
rsync -a --delete --exclude .DS_Store Cue CueMobile CueMac Config "$mirror/"
rsync -a project.yml "$mirror/"
if [[ -f Local.xcconfig ]]; then rsync -a Local.xcconfig "$mirror/"; else rm -f "$mirror/Local.xcconfig"; fi
cd "$mirror"
xcodegen generate --quiet

signing=(CODE_SIGNING_ALLOWED=NO)
case "${1:-}" in
  "") ;;
  --signed)
    signing=(CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=YES)
    ;;
  *)
    echo "Usage: $0 [--signed]" >&2
    exit 2
    ;;
esac

xcodebuild \
  -project Cue.xcodeproj \
  -scheme "Cue Test" \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$derived" \
  "${signing[@]}" \
  build
