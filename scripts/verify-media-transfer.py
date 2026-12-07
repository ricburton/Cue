#!/usr/bin/env python3
"""Exercise the actual Swift transfer engine against a local HTTP range server.

No cloud account, public traffic, app library, or simulator is modified.
The Swift harness uses an ephemeral session; background iOS scheduling is not
proved by these tests. AVFoundation playback is explicitly muted.
Optional trailing mode names run only those focused regression scenarios.
"""
import hashlib
import http.server
import json
import pathlib
import shutil
import subprocess
import sys
import threading
import time
import wave

DRIVER = sys.argv[1]
ROOT = pathlib.Path(sys.argv[2])
fixture = ROOT / "silence.wav"
with wave.open(str(fixture), "wb") as wav:
    wav.setnchannels(2)
    wav.setsampwidth(2)
    wav.setframerate(48_000)
    for _ in range(120):
        wav.writeframes(bytes(48_000 * 4))
media = fixture.read_bytes()
digest = hashlib.sha256(media).hexdigest()
requests = []
request_headers = []
lock = threading.Lock()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def handle(self):
        try:
            super().handle()
        except ConnectionResetError:
            pass  # Expected when the harness exits or rejects a response.

    def do_GET(self):
        header = self.headers.get("Range", "")
        if not header.startswith("bytes="):
            self.send_error(400)
            return
        start, end = map(int, header[6:].split("-"))
        with lock:
            count = sum(path == self.path and a == start for path, a, _ in requests)
            requests.append((self.path, start, end))
            request_headers.append((self.path, start, self.headers.get("If-Match")))
        if self.path == "/stale-source-403" or (self.path == "/etag-rotation-retry" and self.headers.get("If-Match") == '"fixture-v1"'):
            self.send_response(403 if self.path == "/stale-source-403" else 412)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if self.path == "/retry" and start == 0 and count == 0:
            self.send_response(503)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = media[start:end + 1]
        if self.path == "/bad-status":
            self.send_response(200)
            body = media
        else:
            self.send_response(206)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Accept-Ranges", "bytes")
        etag = '"different"' if self.path == "/etag" and start > 0 else '"fixture-v1"'
        if self.path in ("/etag-rotation-retry", "/etag-mismatch-retry"):
            etag = '"fixture-v2"'
        self.send_header("ETag", etag)
        self.send_header("Content-Range", f"bytes {start + (1 if self.path == '/bad-range' else 0)}-{end}/{len(media)}")
        self.end_headers()
        if self.path == "/interrupted" and start == 0 and count == 0:
            body = body[:len(body)//2]
            self.close_connection = True
        try:
            for index in range(0, len(body), 65_536):
                self.wfile.write(body[index:index + 65_536])
                self.wfile.flush()
                # The initial range arrives quickly; later ranges remain observable
                # during process interruption and AVFoundation's seek.
                time.sleep(0.001 if start == 0 else (0.025 if self.path in ("/partial", "/old", "/playback") else 0.001))
        except (BrokenPipeError, ConnectionResetError):
            pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{server.server_port}"


def run(mode, folder=None, route=None):
    path = ROOT / (folder or mode)
    before = len(requests)
    result = subprocess.run([DRIVER, mode, str(path), base + "/" + (route or mode), str(fixture), digest], timeout=55, capture_output=True, text=True)
    print(result.stdout, end="", flush=True)
    if result.returncode:
        print(result.stderr, file=sys.stderr)
        raise AssertionError(f"{mode} failed ({result.returncode})")
    return requests[before:]


regression_modes = ("etag-rotation-retry", "etag-mismatch-retry", "stale-source-delegate", "stale-source-403", "stale-source-restore", "invalid-same-sha", "existing-local-copy")


def run_regression(mode):
    assert mode in regression_modes, f"unknown focused regression: {mode}"
    seen = run(mode)
    if mode.startswith("etag-"):
        assert seen and all(start != 0 for _, start, _ in seen), "ETag retry repeated the durable first range"
        headers = [etag for path, _, etag in request_headers if path == "/" + mode]
        assert '"fixture-v1"' in headers, "fixture did not send obsolete origin validator"
        assert any(etag != '"fixture-v1"' for etag in headers), "Retry reused only the obsolete origin validator"
        print("PASS: changed origin ETag retained completed range, refreshed conditional requests, and final SHA")
    elif mode in ("stale-source-delegate", "stale-source-restore", "existing-local-copy"):
        assert not seen, "controlled delegate regression reached HTTP"
    elif mode == "invalid-same-sha":
        expected_chunks = 1 + (len(media) - 1_048_576 + 4_194_303) // 4_194_304
        assert len(seen) == expected_chunks and sum(end - start + 1 for _, start, end in seen) == len(media), "rejected metadata caused extra media requests"
    else:
        assert len(seen) == 1 and seen[0][0] == "/stale-source-403", "stale-source regression made unexpected requests"


try:
    if sys.argv[3:]:
        for mode in sys.argv[3:]:
            run_regression(mode)
        sys.exit(0)
    valid = run("valid")
    expected_chunks = 1 + (len(media) - 1_048_576 + 4_194_303) // 4_194_304
    assert len(valid) == expected_chunks, ("duplicate taps retransferred chunks", valid)
    assert sum(end - start + 1 for _, start, end in valid) == len(media), "double whole-file transfer"
    print("PASS: repeated taps coalesced; every media byte downloaded exactly once")
    assert not run("offline", "valid"), "offline relaunch touched network"
    print("PASS: offline relaunch and playback used the saved file without HTTP")

    partial = run("partial", "resume", "partial")
    resumed = run("resume", "resume", "partial")
    assert resumed and all(start != 0 for _, start, _ in resumed), "persisted first range repeated"
    print("PASS: interrupted process resumes without repeating the durable first range")

    run("partial", "url-change", "old")
    new = run("resume", "url-change", "new")
    assert new and all(path == "/new" and start != 0 for path, start, _ in new)
    print("PASS: changed CDN URL retains completed bytes and uses refreshed source")

    for mode in ("bad-status", "bad-range", "etag", "checksum", "disk-full", "invalid"):
        seen = run(mode)
        if mode in ("disk-full", "invalid"):
            assert not seen, "invalid/unaffordable download reached network"

    retry = run("retry")
    assert sum(start == 0 for _, start, _ in retry) == 2, retry
    interrupted = run("interrupted")
    assert sum(start == 0 for _, start, _ in interrupted) >= 2, interrupted
    print("PASS: transient HTTP/network interruption automatically retries")
    assert not run("late-cancel-retry"), "controlled cancellation regression reached HTTP"
    for mode in regression_modes:
        run_regression(mode)

    recovery = ROOT / "rename-recovery"
    shutil.copytree(ROOT / "valid", recovery)
    receipt = recovery / (digest + ".json")
    data = json.loads(receipt.read_text())
    data["saved"] = False
    receipt.write_text(json.dumps(data))
    assert not run("rename-recovery"), "atomic-rename crash recovery downloaded again"
    print("PASS: crash between atomic rename and receipt recovered by local verification")

    run("playback")
    print("PASS: all actual Swift range, resume, validation, offline, and AVFoundation checks")
finally:
    server.shutdown()
