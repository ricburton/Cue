#!/bin/bash
# Install the pinned helper runtime in a private versioned directory. No system tools are changed.
set -euo pipefail
umask 077
parent="${1:?Pass the directory for Cue’s helper runtimes}"
# Check the native hardware even when the installing Terminal is running in Rosetta.
if [[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || true)" == 1 ]]; then
  arch=arm64
  python_arch=aarch64
  python_sha=20f92cc152f5aa46ea47acace237833feb7c1b2a538e7845cca186aa69f99041
  node_sha=3c50870c74752340f1413be9b5005f1b1d71dbbe8e1a890a9425568614a75b5b
  ffmpeg_sha=8923876afa8db5585022d7860ec7e589af192f441c56793971276d450ed3bbfa
  ffprobe_sha=d986a8ec7b030899fe66a8a288ed809a3543338705a3ce178cfb85869c5d80be
else
  arch=x64
  python_arch=x86_64
  python_sha=55b6910ea46be6277d7076bae8a837f941907af146cba5327076a6d3e22d63ae
  node_sha=c31d8e8e0312aa534472f9bbc08745cc00df11ec32038a29a52c34a486478741
  ffmpeg_sha=929b375c1182d956c51f7ac25e0b2b0411fb01f6f407aa15c9758efeb4242106
  ffprobe_sha=d4da574d6e2e197bd259b47d69cf262df9e312af24ad960444f6d806d3d4c186
fi
python_version=3.13.18
python_build=20261211
node_version=22.24.0
ffmpeg_build=b6.1.1
target="$parent/$arch-py$python_version-$python_build-node$node_version-ffmpeg$ffmpeg_build"
[[ ! -L "$parent" && ! -L "$target" ]] || { echo 'Unexpected link at the runtime destination.' >&2; exit 1; }
mkdir -p "$parent"
if [[ -d "$target" ]]; then
  printf '%s\n' "$target"
  exit 0
fi
stage="$(mktemp -d "$parent/.install.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/runtime/bin"
fetch() {
  echo "Fetching $1…" >&2
  /usr/bin/curl --proto '=https' --proto-redir '=https' -fLsS --retry 3 --connect-timeout 20 --max-time 600 "$2" -o "$stage/$1"
  local actual
  actual="$(/usr/bin/shasum -a 256 "$stage/$1" | /usr/bin/cut -d' ' -f1)"
  [[ "$actual" == "$3" ]] || { echo "Checksum verification failed for $1." >&2; exit 1; }
}
fetch python.tar.gz "https://github.com/astral-sh/python-build-standalone/releases/download/$python_build/cpython-$python_version%2B$python_build-$python_arch-apple-darwin-install_only_stripped.tar.gz" "$python_sha"
/usr/bin/tar -xzf "$stage/python.tar.gz" -C "$stage/runtime"
fetch node.tar.gz "https://nodejs.org/dist/v$node_version/node-v$node_version-darwin-$arch.tar.gz" "$node_sha"
/usr/bin/tar -xzf "$stage/node.tar.gz" -C "$stage" "node-v$node_version-darwin-$arch/bin/node"
mv "$stage/node-v$node_version-darwin-$arch/bin/node" "$stage/runtime/bin/node"
ffmpeg_url="https://github.com/eugeneware/ffmpeg-static/releases/download/$ffmpeg_build"
for binary in ffmpeg ffprobe; do
  if [[ "$binary" == ffmpeg ]]; then checksum="$ffmpeg_sha"; else checksum="$ffprobe_sha"; fi
  fetch "$binary.gz" "$ffmpeg_url/$binary-darwin-$arch.gz" "$checksum"
  /usr/bin/gunzip -c "$stage/$binary.gz" > "$stage/runtime/bin/$binary"
  chmod 755 "$stage/runtime/bin/$binary"
  "$stage/runtime/bin/$binary" -version >/dev/null
done
"$stage/runtime/bin/node" --version >/dev/null
"$stage/runtime/python/bin/python3" -c 'import ssl, venv, ensurepip'
mv "$stage/runtime" "$target"
printf '%s\n' "$target"
