"""Loopback-only development server with the same single-range contract as R2.

Not the production service: deploy objects directly to R2. Directory listing,
path traversal and symlinks outside the explicit fixture root are forbidden.
"""
import argparse
from functools import partial
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import mimetypes
from pathlib import Path
import re
from urllib.parse import unquote, urlsplit


def interval(header, size):
    match = re.fullmatch(r"bytes=(\d*)-(\d*)", header)
    if not match or size == 0 or not any(match.groups()):
        raise ValueError("Invalid single byte range")
    first, last = match.groups()
    if not first:
        suffix = int(last)
        if suffix <= 0:
            raise ValueError("Empty suffix")
        return max(0, size - suffix), size - 1
    start = int(first)
    end = min(int(last), size - 1) if last else size - 1
    if start >= size or end < start:
        raise ValueError("Unsatisfiable range")
    return start, end


class RangeHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def __init__(self, *args, directory, **kwargs):
        self.directory = Path(directory).resolve()
        super().__init__(*args, **kwargs)

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, HEAD, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Range, If-Range, If-None-Match")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_HEAD(self):
        self.serve(body=False)

    def do_GET(self):
        self.serve(body=True)

    def serve(self, body):
        relative = unquote(urlsplit(self.path).path).lstrip("/")
        path = (self.directory / relative).resolve()
        if not path.is_relative_to(self.directory) or not path.is_file():
            self.send_error(404)
            return
        size = path.stat().st_size
        # Fixture server only: stable per-representation ETag, no memory-sized reads.
        digest = hashlib.sha256()
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
        etag = '"' + digest.hexdigest() + '"'
        if self.headers.get("If-None-Match") in (etag, "*"):
            self.send_response(304)
            self.send_header("ETag", etag)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        start, end, status = 0, size - 1, 200
        requested = self.headers.get("Range")
        if requested and self.headers.get("If-Range", etag) == etag:
            try:
                start, end = interval(requested, size)
                status = 206
            except ValueError:
                self.send_response(416)
                self.send_header("Content-Range", f"bytes */{size}")
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
        self.send_response(status)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Type", mimetypes.guess_type(path)[0] or "application/octet-stream")
        self.send_header("Content-Length", str(max(0, end - start + 1)))
        self.send_header("ETag", etag)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Expose-Headers", "ETag, Content-Range, Content-Length, Accept-Ranges")
        self.send_header("Cache-Control", "no-cache, no-transform")
        if status == 206:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        if body:
            try:
                with path.open("rb") as source:
                    source.seek(start)
                    remaining = end - start + 1
                    while remaining > 0:
                        chunk = source.read(min(1024 * 1024, remaining))
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        remaining -= len(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass  # AVPlayer may cancel a range after seeking.


def make_server(directory, port=8765):
    return ThreadingHTTPServer(("127.0.0.1", port), partial(RangeHandler, directory=directory))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", help="Only this directory is served")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()
    if not Path(args.directory).is_dir():
        parser.error("Fixture directory does not exist")
    with make_server(args.directory, args.port) as server:
        print(f"Fixture server: http://127.0.0.1:{server.server_port}/catalog.json", flush=True)
        server.serve_forever()
