#!/usr/bin/env bash
# The Mac synth's offline harness: a command-line tool compiled from CueMac/Synth plus
# scripts/synth-harness, generated and built in its own mirror so it never depends on (or
# collides with) the rest of the Mac app, build-mac.sh, or the app's data and permissions.
#
#   scripts/synth-harness.sh --build                          # (re)build the tool
#   scripts/synth-harness.sh -synthRender all -synthOut DIR   # contact sheet per visual
#   scripts/synth-harness.sh -synthRender nebula,orb -synthBench 1 -synthPalette 3
#
# The working-tree shaders are compiled into a library for every run. Real-audio frames come from
# a local Cercle set in iCloud Drive/Cue Mixes when it is downloaded (or pass -synthAudio FILE).
set -euo pipefail
cd "$(dirname "$0")/.."

mirror="$HOME/Library/Developer/Cue-synth-src"
derived="$HOME/Library/Developer/Xcode/DerivedData/Cue-synth"
tool="$derived/Build/Products/Release/synth-harness"

build() {
  command -v xcodegen >/dev/null 2>&1 || { echo "error: XcodeGen is required (brew install xcodegen)." >&2; exit 1; }
  mkdir -p "$mirror"
  rsync -a --delete --exclude '*.metal' --exclude '*.h' --exclude 'Visuals' CueMac/Synth/ "$mirror/Synth/"
  rsync -a --delete scripts/synth-harness/ "$mirror/Harness/"
  cat > "$mirror/project.yml" <<'YML'
name: CueSynthHarness
options:
  deploymentTarget:
    macOS: "15.0"
targets:
  synth-harness:
    type: tool
    platform: macOS
    sources: [Synth, Harness]
    settings:
      base:
        SWIFT_VERSION: "5.0"
        SWIFT_DEFAULT_ACTOR_ISOLATION: MainActor
        SWIFT_APPROACHABLE_CONCURRENCY: YES
        CODE_SIGN_IDENTITY: "-"
        CODE_SIGN_STYLE: Manual
        ENABLE_HARDENED_RUNTIME: NO
schemes:
  synth-harness:
    build:
      targets:
        synth-harness: all
YML
  (cd "$mirror" && xcodegen generate --quiet)
  xcodebuild -project "$mirror/CueSynthHarness.xcodeproj" -scheme synth-harness -configuration Release \
    -destination 'platform=macOS' -derivedDataPath "$derived" build 2>&1 \
    | grep -E "error:|warning: .*/(Synth|Harness)/|BUILD (SUCCEEDED|FAILED)" || true
  [[ -x "$tool" ]] || { echo "error: harness build failed" >&2; exit 1; }
}

if [[ "${1:-}" == "--build" ]]; then
  rm -f "$tool"
  build
  echo "Built $tool"
  exit 0
fi
[[ -x "$tool" ]] || build

lib="${TMPDIR:-/tmp}/cue-synth-lib"
rm -rf "$lib"; mkdir -p "$lib"
for f in CueMac/Synth/SynthCore.metal CueMac/Synth/Visuals/*.metal; do
  xcrun -sdk macosx metal -mmacosx-version-min=15.0 -ffast-math -c "$f" -o "$lib/$(basename "${f%.metal}").air"
done
xcrun -sdk macosx metallib "$lib"/*.air -o "$lib/synth.metallib"

args=(-synthMetallib "$lib/synth.metallib" "$@")
if [[ " $* " != *" -synthAudio "* ]]; then
  audio="$HOME/Library/Mobile Documents/com~apple~CloudDocs/Cue Mixes/Above & Beyond for Cercle in Guatape, Colombia.mp4"
  # Only use it if its bytes are on this Mac (reading an iCloud placeholder would download it).
  if [[ -f "$audio" ]] && ! ls -lO "$audio" | grep -q dataless; then
    args+=(-synthAudio "$audio" -synthAudioStart 1800)
  fi
fi
exec "$tool" "${args[@]}"
