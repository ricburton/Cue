#!/bin/bash
# Package an already-built Mac app and its current-user import helper.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
derived="${CUE_MAC_DERIVED_DATA:-$HOME/Library/Developer/Xcode/DerivedData/Cue-mac}"
app="${1:-$derived/Build/Products/Debug/Cue.app}"
output="${2:-$root/build/Cue-Mac.zip}"
if [[ $# -gt 2 || "${1:-}" == "--help" ]]; then
  echo "Usage: $0 [path/to/Cue.app [path/to/Cue-Mac.zip]]"
  exit "$(( $# > 2 ))"
fi
[[ -d "$app" ]] || { echo "Missing Cue.app at $app. Build it with scripts/build-mac.sh or pass the app path." >&2; exit 1; }
plist="$app/Contents/Info.plist"
read_key() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
[[ "$(read_key CFBundlePackageType)" == APPL && "$(read_key CFBundleSupportedPlatforms:0)" == MacOSX ]]
executable="$(read_key CFBundleExecutable)"
[[ "$executable" != */* && -x "$app/Contents/MacOS/$executable" ]]
architectures="$(/usr/bin/lipo -archs "$app/Contents/MacOS/$executable")"
/usr/bin/codesign --verify --deep --strict "$app"
# Refuse common private artifacts even if accidentally added to the app's resources.
unwanted="$(/usr/bin/find "$app" \( -iname 'secrets.plist' -o -iname '*.p8' -o -iname '*.p12' -o -iname '*.pem' -o -iname '*.env' -o -name '.env' -o -name 'connection.json' \) -print -quit)"
[[ -z "$unwanted" ]] || { echo "Found a private configuration or key file inside the app bundle." >&2; exit 1; }

mkdir -p "$(dirname "$output")"
stage="$(mktemp -d "$(dirname "$output")/.cue-package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
folder="$stage/Cue for Mac"
mkdir -p "$folder/Helper/scripts" "$folder/Helper/infrastructure/media"
ditto --norsrc --noextattr --noacl "$app" "$folder/Cue.app"
install -m 755 "$root/scripts/install-cue-mac.command" "$folder/Install Cue.command"
install -m 755 "$root/scripts/cue-mac-runtime.sh" "$folder/Helper/scripts/cue-mac-runtime.sh"
install -m 644 "$root/scripts/install-youtube-helper.py" "$folder/Helper/scripts/install-youtube-helper.py"
for name in youtube_import.py catalog.py incremental.py requirements.txt; do
  install -m 644 "$root/infrastructure/media/$name" "$folder/Helper/infrastructure/media/$name"
done
printf '%s\n' "$architectures" > "$folder/Helper/architectures.txt"
ditto -c -k --norsrc --noextattr --noacl --keepParent "$folder" "$stage/distribution.zip"
unzip -tq "$stage/distribution.zip" >/dev/null
mv -f "$stage/distribution.zip" "$output"
printf 'Built %s (%s)\n' "$output" "$architectures"
