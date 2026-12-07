#!/usr/bin/env bash
# End-to-end moments sync: the production Swift BookmarkManager and payload types against
# both server implementations on loopback, plus each server's own unit tests.
#   1. infrastructure/moments/moments_server.py (self-host Python server)
#   2. infrastructure/moments/cloudflare/worker.mjs (the deployed Worker) under
#      `wrangler dev --local` (real workerd + simulated R2). Needs npx; set
#      CUE_MOMENTS_WORKERD=0 to skip it.
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/cue-moments.XXXXXX")"
server_pid=""
workerd_port=""
cleanup() {
  local status=$?
  # Nothing left to kill is fine: the trap must not turn a passing run into a failure.
  [[ -n "$server_pid" ]] && kill "$server_pid" 2>/dev/null || true
  [[ -n "$workerd_port" ]] && pkill -f "wrangler.*dev --local --port $workerd_port" 2>/dev/null || true
  rm -rf "$work"
  exit "$status"
}
trap cleanup EXIT

(cd infrastructure/moments && python3 -m unittest discover -s tests 2>&1 | tail -3)
(cd infrastructure/moments/cloudflare && node --test test/worker.test.mjs 2>&1 | grep -E "^# (pass|fail)")

# Compile from copies: iCloud can touch files under ~/Documents mid-build.
cp Cue/MomentsSyncState.swift Cue/VideoBookmark.swift Cue/ListeningLog.swift "$work/"
cp scripts/verify-moments-sync.swift "$work/main.swift"  # top-level code must live in main.swift
xcrun swiftc -swift-version 5 -default-isolation MainActor \
  "$work/MomentsSyncState.swift" "$work/VideoBookmark.swift" "$work/ListeningLog.swift" "$work/main.swift" \
  -o "$work/driver"

free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
# Any HTTP answer means it's up (the Worker authenticates every path, so no open health route).
wait_ready() {
  for _ in $(seq "$2"); do
    [[ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$1/healthz")" != 000 ]] && return
    sleep "$3"
  done
  echo "server on port $1 did not start" >&2; return 1
}

echo "== Python server"
port="$(free_port)"
token="$(python3 infrastructure/moments/moments_server.py new-key --root "$work/server" | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')"
python3 infrastructure/moments/moments_server.py serve --root "$work/server" --port "$port" 2>"$work/server.log" &
server_pid=$!
wait_ready "$port" 50 0.1
CUE_MOMENTS_URL="http://127.0.0.1:$port" CUE_MOMENTS_TOKEN="$token" CUE_MOMENTS_SCRATCH="$work/devices-python" "$work/driver"
kill "$server_pid"; wait "$server_pid" 2>/dev/null || true; server_pid=""

if [[ "${CUE_MOMENTS_WORKERD:-1}" == 1 ]]; then
  echo "== Cloudflare Worker (wrangler dev: local workerd + R2)"
  workerd_port="$(free_port)"
  mkdir -p "$work/workerd"
  cp infrastructure/moments/cloudflare/worker.mjs "$work/workerd/"
  printf 'name = "cue-moments-verify"\nmain = "worker.mjs"\ncompatibility_date = "2025-09-01"\n[vars]\nMOMENTS_LIBRARY = "verify"\n[[r2_buckets]]\nbinding = "MOMENTS_BUCKET"\nbucket_name = "cue-moments-verify"\n' > "$work/workerd/wrangler.toml"
  printf 'MOMENTS_TOKEN_SHA256=%s\n' "$(printf %s "$token" | shasum -a 256 | cut -d' ' -f1)" > "$work/workerd/.dev.vars"
  (cd "$work/workerd" && exec npx --yes wrangler@4 dev --local --port "$workerd_port") >"$work/workerd.log" 2>&1 &
  server_pid=$!
  wait_ready "$workerd_port" 120 1 || { tail -20 "$work/workerd.log"; exit 1; }
  CUE_MOMENTS_URL="http://127.0.0.1:$workerd_port" CUE_MOMENTS_TOKEN="$token" CUE_MOMENTS_SCRATCH="$work/devices-workerd" "$work/driver"
fi
