#!/bin/bash
# Finder entry point included in the Cue for Mac distribution.
set -euo pipefail
umask 077
folder="$(cd "$(dirname "$0")" && pwd)"
source_app="$folder/Cue.app"
helper_files="$folder/Helper"
applications="$HOME/Applications"
destination="$applications/Cue.app"
support="$HOME/Library/Application Support/Cue YouTube"
fail() { echo "Cue setup: $*" >&2; exit 1; }
[[ "$(id -u)" != 0 ]] || fail "Open Install Cue.command as the Mac user who will run Cue."
[[ -d "$source_app" && -f "$helper_files/scripts/install-youtube-helper.py" ]] || fail "Extract the entire Cue for Mac folder, then open Install Cue.command inside it."
plist_key() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"; }
bundle_id="$(plist_key "$source_app" CFBundleIdentifier)"
min_os="$(plist_key "$source_app" LSMinimumSystemVersion)"
mac_os="$(/usr/bin/sw_vers -productVersion)"
/usr/bin/awk -v have="$mac_os" -v need="$min_os" 'BEGIN {
  split(have, h, "."); split(need, n, ".");
  for (i = 1; i <= 3; i++) { if (h[i]+0 > n[i]+0) exit 0; if (h[i]+0 < n[i]+0) exit 1 }
}' || fail "This build needs macOS $min_os or later. This Mac runs $mac_os."
arch="$(/usr/bin/uname -m)"
if [[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || true)" == 1 ]]; then arch=arm64; fi
/usr/bin/grep -qw "$arch" "$helper_files/architectures.txt" || fail "This Mac needs a build for $arch. This package contains $(cat "$helper_files/architectures.txt")."
/usr/bin/codesign --verify --deep --strict "$source_app" || fail "Cue.app failed its signature check. Download the package again."
[[ ! -L "$support" && ! -L "$destination" ]] || fail "The helper directory or app destination is a symbolic link."
if [[ -e "$destination" ]]; then
  [[ "$(plist_key "$destination" CFBundleIdentifier)" == "$bundle_id" ]] || fail "A different app already occupies $destination."
fi
mkdir -p "$support" "$applications"
[[ -O "$support" ]] || fail "The helper folder must belong to the signed-in user."
lock="$support/install.lock"
/usr/bin/shlock -p $$ -f "$lock" || fail "Another Cue installation is in progress."
stage=""
cleanup() {
  local result=$?
  if [[ -n "$stage" && -d "$stage" ]]; then
    if (( result != 0 )) && [[ -d "$stage/previous.app" ]]; then
      if [[ -d "$destination" ]]; then mv "$destination" "$stage/unfinished.app"; fi
      if ! mv "$stage/previous.app" "$destination"; then
        echo "Your previous Cue app is at $stage/previous.app." >&2
        rm -f "$lock"
        return
      fi
    fi
    rm -rf "$stage"
  fi
  rm -f "$lock"
  if (( result != 0 )); then echo "Cue setup did not finish. Correct the error above and reopen Install Cue.command." >&2; fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

echo "Preparing Cue and its YouTube and SoundCloud helper…"
runtime="$("$helper_files/scripts/cue-mac-runtime.sh" "$support/runtimes")"
export PATH="$runtime/bin:$runtime/python/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# Stage the verified app on its destination volume before asking the helper to start.
stage="$(mktemp -d "$applications/.cue-install.XXXXXXXX")"
/usr/bin/ditto "$source_app" "$stage/Cue.app"
/usr/bin/codesign --verify --deep --strict "$stage/Cue.app"
if [[ -d "$destination" ]]; then
  # Quit exactly this user's installed copy so LaunchServices opens the updated executable.
  closing="$(/usr/bin/osascript -l JavaScript - "$bundle_id" "$destination" <<'JXA'
ObjC.import('AppKit')
function run(args) {
  const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(args[0])
  const closing = []
  for (let index = 0; index < apps.count; index++) {
    const app = apps.objectAtIndex(index)
    if (ObjC.unwrap(app.bundleURL.path) === args[1]) {
      if (!app.terminate) throw Error("Please quit Cue, then reopen Install Cue.command.")
      closing.push(app.processIdentifier)
    }
  }
  return closing.join(" ")
}
JXA
)"
  for pid in $closing; do
    deadline=$((SECONDS + 15))
    while kill -0 "$pid" 2>/dev/null; do
      (( SECONDS < deadline )) || fail "Cue is still open. Finish quitting and reopen Install Cue.command."
      sleep 0.2
    done
  done
  mv "$destination" "$stage/previous.app"
fi
mv "$stage/Cue.app" "$destination"
# First launch initializes Cue's sandbox container before the helper writes its connection.
if ! /usr/bin/open -g "$destination"; then
  mv "$destination" "$stage/Cue.app"
  fail "macOS could not open Cue.app. Check System Settings → Privacy & Security, then retry."
fi
"$runtime/python/bin/python3" "$helper_files/scripts/install-youtube-helper.py" \
  --bundle-id "$bundle_id" --python "$runtime/python/bin/python3"
/usr/bin/open "$destination"
printf '\nCue is installed at %s. Open Download from Link… to import music.\n' "$destination"
