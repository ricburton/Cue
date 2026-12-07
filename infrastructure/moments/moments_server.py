#!/usr/bin/env python3
"""Cue saved-moments sync server (`POST /v1/moments/sync`).

The iOS and Mac apps send their complete moments state (bookmarks plus delete
tombstones). The server merges it into the account's stored state, persists the
result atomically, keeps the previous state as a recovery snapshot and returns
the merged state with a content revision. Merging is a set union in which a
tombstone always wins, so requests are idempotent and may arrive in any order.

Accounts are private recovery keys. Only SHA-256 hashes of keys are stored:

    moments_server.py new-key --root DIR [--endpoint https://host]
    moments_server.py serve --root DIR [--host 127.0.0.1] [--port 8787] [--cert C --key K]
    moments_server.py snapshots --root DIR [--account HASH]
    moments_server.py restore --root DIR --account HASH --snapshot FILE

The apps require HTTPS; bind to loopback and put `tailscale serve`, Caddy or a
Cloudflare tunnel in front, or pass --cert/--key. See docs/moments-sync.md.
"""
import argparse
import datetime as dt
import hashlib
import hmac
import json
import logging
import math
import os
import re
import secrets
import ssl
import sys
import tempfile
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCHEMA_VERSION = 1
MAX_BOOKMARKS = 10_000
MAX_DELETED = 50_000
MAX_REQUEST_BYTES = 4 * 1024 * 1024
MAX_SAFE_INTEGER = 9_007_199_254_740_991
SNAPSHOTS_KEPT = 500
SYNC_PATH = "/v1/moments/sync"
PROGRESS_PATH = "/v1/progress/sync"
NOTES_PATH = "/v1/notes/sync"
LISTENING_PATH = "/v1/listening/sync"
MAX_DEVICES = 20
MAX_LISTENING_BYTES = 512 * 1024
MAX_NOTES = 10_000
MAX_NOTE_LENGTH = 120
MAX_PROGRESS = 5_000
TOKEN_PATTERN = re.compile(r"[A-Za-z0-9_-]{43,128}")
UUID_PATTERN = re.compile(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")

log = logging.getLogger("cue.moments")


class InvalidData(ValueError):
    """The payload does not satisfy the shared schema (HTTP 400)."""


class ConflictingRecord(ValueError):
    """Two records share an ID but disagree (HTTP 409). Nothing is written."""


def _number(value, low, high):
    # bool is an int subclass in Python; JSON true/false is never a valid number here.
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise InvalidData("expected a number")
    value = float(value)
    if not math.isfinite(value) or value < low or value > high:
        raise InvalidData("number out of range")
    return value


def _uuid(value):
    if not isinstance(value, str) or not UUID_PATTERN.fullmatch(value):
        raise InvalidData("expected a UUID")
    return value.upper()


def _bookmark(raw):
    if not isinstance(raw, dict) or set(raw) != {"id", "videoIdentifier", "timestamp", "createdAt"}:
        raise InvalidData("bookmark fields")
    identifier = raw["videoIdentifier"]
    if (not isinstance(identifier, str) or not identifier or len(identifier.encode("utf-8")) > 1024
            or any(ord(c) < 32 for c in identifier)):
        raise InvalidData("videoIdentifier")
    return {
        "id": _uuid(raw["id"]),
        "videoIdentifier": identifier,
        "timestamp": _number(raw["timestamp"], 0, MAX_SAFE_INTEGER),
        "createdAt": _number(raw["createdAt"], -MAX_SAFE_INTEGER, MAX_SAFE_INTEGER),
    }


def validated(payload):
    """Return the canonical state (sorted, tombstoned records removed) or raise."""
    if not isinstance(payload, dict) or payload.get("schemaVersion") != SCHEMA_VERSION:
        raise InvalidData("schemaVersion")
    bookmarks, deleted_ids = payload.get("bookmarks"), payload.get("deletedIDs")
    if not isinstance(bookmarks, list) or not isinstance(deleted_ids, list):
        raise InvalidData("state fields")
    if len(bookmarks) > MAX_BOOKMARKS or len(deleted_ids) > MAX_DELETED:
        raise InvalidData("too many records")
    deleted = {_uuid(value) for value in deleted_ids}
    records = {}
    for raw in bookmarks:
        bookmark = _bookmark(raw)
        existing = records.get(bookmark["id"])
        if existing is not None and existing != bookmark:
            raise ConflictingRecord(bookmark["id"])
        records[bookmark["id"]] = bookmark
    return {
        "schemaVersion": SCHEMA_VERSION,
        "bookmarks": [records[key] for key in sorted(records) if key not in deleted],
        "deletedIDs": sorted(deleted),
    }


def merged(lhs, rhs):
    lhs, rhs = validated(lhs), validated(rhs)
    deleted = sorted(set(lhs["deletedIDs"]) | set(rhs["deletedIDs"]))
    if len(deleted) > MAX_DELETED:
        raise InvalidData("too many tombstones")
    # Deduplicate before validating: the record cap applies to unique moments, not to both copies.
    records = {}
    for bookmark in lhs["bookmarks"] + rhs["bookmarks"]:
        existing = records.get(bookmark["id"])
        if existing is not None and existing != bookmark:
            raise ConflictingRecord(bookmark["id"])
        records[bookmark["id"]] = bookmark
    return validated({"schemaVersion": SCHEMA_VERSION, "bookmarks": list(records.values()), "deletedIDs": deleted})


def validated_progress(payload):
    """Resume positions: {"schemaVersion": 1, "entries": {mediaKey: {"position", "updatedAt"}}}."""
    if not isinstance(payload, dict) or payload.get("schemaVersion") != SCHEMA_VERSION:
        raise InvalidData("schemaVersion")
    entries = payload.get("entries")
    if not isinstance(entries, dict) or len(entries) > MAX_PROGRESS:
        raise InvalidData("entries")
    result = {}
    for key, entry in entries.items():
        if (not key or len(key.encode("utf-8")) > 1024 or any(ord(c) < 32 for c in key)
                or not isinstance(entry, dict) or set(entry) != {"position", "updatedAt"}):
            raise InvalidData("progress entry")
        result[key] = {"position": _number(entry["position"], 0, MAX_SAFE_INTEGER),
                       "updatedAt": _number(entry["updatedAt"], -MAX_SAFE_INTEGER, MAX_SAFE_INTEGER)}
    return {"schemaVersion": SCHEMA_VERSION, "entries": result}


def merged_progress(lhs, rhs):
    """Last writer wins per media key (ties keep the further position); the oldest are dropped past the cap."""
    lhs, rhs = validated_progress(lhs), validated_progress(rhs)
    entries = dict(lhs["entries"])
    for key, entry in rhs["entries"].items():
        current = entries.get(key)
        if current is None or (entry["updatedAt"], entry["position"]) > (current["updatedAt"], current["position"]):
            entries[key] = entry
    if len(entries) > MAX_PROGRESS:
        newest = sorted(entries, key=lambda k: entries[k]["updatedAt"], reverse=True)[:MAX_PROGRESS]
        entries = {key: entries[key] for key in newest}
    return {"schemaVersion": SCHEMA_VERSION, "entries": dict(sorted(entries.items()))}


def validated_notes(payload):
    """Moment names: {"schemaVersion": 1, "notes": {momentUUID: {"text", "updatedAt"}}}."""
    if not isinstance(payload, dict) or payload.get("schemaVersion") != SCHEMA_VERSION:
        raise InvalidData("schemaVersion")
    notes = payload.get("notes")
    if not isinstance(notes, dict) or len(notes) > MAX_NOTES:
        raise InvalidData("notes")
    result = {}
    for key, entry in notes.items():
        if (not isinstance(entry, dict) or set(entry) != {"text", "updatedAt"} or not isinstance(entry["text"], str)
                or len(entry["text"]) > MAX_NOTE_LENGTH or any(ord(c) < 32 for c in entry["text"])):
            raise InvalidData("note")
        result[_uuid(key)] = {"text": entry["text"],
                              "updatedAt": _number(entry["updatedAt"], -MAX_SAFE_INTEGER, MAX_SAFE_INTEGER)}
    return {"schemaVersion": SCHEMA_VERSION, "notes": result}


def merged_notes(lhs, rhs):
    """Newest updatedAt wins per moment; a tie keeps the larger text (deterministic)."""
    lhs, rhs = validated_notes(lhs), validated_notes(rhs)
    notes = dict(lhs["notes"])
    for key, entry in rhs["notes"].items():
        current = notes.get(key)
        if current is None or (entry["updatedAt"], entry["text"]) > (current["updatedAt"], current["text"]):
            notes[key] = entry
    if len(notes) > MAX_NOTES:
        newest = sorted(notes, key=lambda k: notes[k]["updatedAt"], reverse=True)[:MAX_NOTES]
        notes = {key: notes[key] for key in newest}
    return {"schemaVersion": SCHEMA_VERSION, "notes": dict(sorted(notes.items()))}


def _device_log(entry):
    """One device's log: {"updatedAt", "days": {"yyyy-MM-dd": {mixKey: seconds}}, "titles": {mixKey: title}}."""
    if not isinstance(entry, dict) or set(entry) != {"updatedAt", "days", "titles"}:
        raise InvalidData("device log")
    days, titles = entry["days"], entry["titles"]
    if not isinstance(days, dict) or not isinstance(titles, dict):
        raise InvalidData("device log")
    for day, mixes in days.items():
        if not isinstance(day, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", day) or not isinstance(mixes, dict):
            raise InvalidData("day")
        for key, seconds in mixes.items():
            if not isinstance(key, str) or not key or len(key.encode()) > 1024:
                raise InvalidData("mix key")
            _number(seconds, 0, 86_400)
    for key, title in titles.items():
        if (not isinstance(key, str) or not key or len(key.encode()) > 1024
                or not isinstance(title, str) or len(title.encode()) > 1024):
            raise InvalidData("title")
    return {"updatedAt": _number(entry["updatedAt"], -MAX_SAFE_INTEGER, MAX_SAFE_INTEGER),
            "days": days, "titles": titles}


def validated_listening(payload):
    """Per-device listening logs: {"schemaVersion": 1, "devices": {deviceUUID: log}}. Each device
    replaces only its own entry (newest updatedAt wins), so devices never conflict."""
    if not isinstance(payload, dict) or payload.get("schemaVersion") != SCHEMA_VERSION:
        raise InvalidData("schemaVersion")
    devices = payload.get("devices")
    if not isinstance(devices, dict) or len(devices) > MAX_DEVICES:
        raise InvalidData("devices")
    return {"schemaVersion": SCHEMA_VERSION, "devices": {_uuid(key): _device_log(value) for key, value in devices.items()}}


def merged_listening(lhs, rhs):
    lhs, rhs = validated_listening(lhs), validated_listening(rhs)
    devices = dict(lhs["devices"])
    for key, entry in rhs["devices"].items():
        if key not in devices or entry["updatedAt"] > devices[key]["updatedAt"]:
            devices[key] = entry
    # Keep the most recently updated devices that fit: reinstalls and retired devices leave
    # entries behind, and a full map must never lock out the devices still in use.
    kept = sorted(devices.items(), key=lambda item: item[1]["updatedAt"], reverse=True)[:MAX_DEVICES]

    def build(entries):
        return {"schemaVersion": SCHEMA_VERSION, "devices": dict(sorted(entries))}

    def size(state):
        return len(json.dumps(state, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode())

    result = build(kept)
    while len(kept) > 1 and size(result) > MAX_LISTENING_BYTES:
        kept = kept[:-1]
        result = build(kept)
    if size(result) > MAX_LISTENING_BYTES:
        raise InvalidData("listening log too large")
    return result


def canonical_bytes(state):
    return json.dumps(state, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()


def revision(state):
    return hashlib.sha256(canonical_bytes(state)).hexdigest()


def iso_now():
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def token_hash(token):
    return hashlib.sha256(token.encode()).hexdigest()


def _write_atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(dir=path.parent, prefix=".tmp-")
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    except BaseException:
        Path(temporary).unlink(missing_ok=True)
        raise
    directory = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


class MomentsStore:
    """Per-account state under ROOT/accounts/<key hash>/. Thread-safe within one process."""

    def __init__(self, root):
        self.root = Path(root)
        self.keys_path = self.root / "keys.json"
        self._locks = {}
        self._guard = threading.Lock()

    def _lock(self, account):
        with self._guard:
            return self._locks.setdefault(account, threading.Lock())

    def registered(self):
        try:
            return set(json.loads(self.keys_path.read_text())["sha256"])
        except FileNotFoundError:
            return set()

    def register(self, token):
        with self._guard:
            keys = self.registered() | {token_hash(token)}
            _write_atomic(self.keys_path, json.dumps({"sha256": sorted(keys)}, indent=2).encode())

    def account_for(self, token):
        if not isinstance(token, str) or not TOKEN_PATTERN.fullmatch(token):
            return None
        candidate = token_hash(token)
        # Constant-time comparison against every registered hash.
        found = None
        for known in self.registered():
            if hmac.compare_digest(known, candidate):
                found = known
        return found

    def _state_path(self, account):
        return self.root / "accounts" / account / "state.json"

    def load(self, account):
        try:
            return validated(json.loads(self._state_path(account).read_text()))
        except FileNotFoundError:
            return validated({"schemaVersion": SCHEMA_VERSION, "bookmarks": [], "deletedIDs": []})

    def sync_progress(self, account, incoming):
        path = self.root / "accounts" / account / "progress.json"
        with self._lock(account):
            try:
                current = validated_progress(json.loads(path.read_text()))
            except FileNotFoundError:
                current = {"schemaVersion": SCHEMA_VERSION, "entries": {}}
            result = merged_progress(current, incoming)
            if result != current:
                _write_atomic(path, canonical_bytes(result))
            return result

    def sync_listening(self, account, incoming):
        path = self.root / "accounts" / account / "listening.json"
        with self._lock(account):
            try:
                current = validated_listening(json.loads(path.read_text()))
            except FileNotFoundError:
                current = {"schemaVersion": SCHEMA_VERSION, "devices": {}}
            except (InvalidData, ValueError):
                # Unlike moments, listening is rebuilt from scratch: every device sends its
                # whole log on each sync. A stored file that no longer validates must not
                # refuse every device forever.
                current = {"schemaVersion": SCHEMA_VERSION, "devices": {}}
            result = merged_listening(current, incoming)
            if result != current:
                _write_atomic(path, canonical_bytes(result))
            return result

    def sync_notes(self, account, incoming):
        path = self.root / "accounts" / account / "notes.json"
        with self._lock(account):
            try:
                current = validated_notes(json.loads(path.read_text()))
            except FileNotFoundError:
                current = {"schemaVersion": SCHEMA_VERSION, "notes": {}}
            result = merged_notes(current, incoming)
            if result != current:
                _write_atomic(path, canonical_bytes(result))
            return result

    def sync(self, account, incoming):
        with self._lock(account):
            current = self.load(account)
            result = merged(current, incoming)
            if result != current:
                path = self._state_path(account)
                if path.exists():
                    snapshots = path.parent / "snapshots"
                    stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
                    _write_atomic(snapshots / f"{stamp}-{revision(current)[:12]}.json", canonical_bytes(current))
                    for old in sorted(snapshots.glob("*.json"))[:-SNAPSHOTS_KEPT]:
                        old.unlink(missing_ok=True)
                _write_atomic(path, canonical_bytes(result))
                log.info("account %s: %d moments, %d tombstones (changed)", account[:8],
                         len(result["bookmarks"]), len(result["deletedIDs"]))
            return {**result, "revision": revision(result), "backedUpAt": iso_now()}


def restored_state(current, snapshot):
    """Current state plus every snapshot moment it lacks.

    Tombstones never expire (a device that still holds one would delete the moment again),
    so a deleted moment comes back as a copy with a new ID. Moments already present at the
    same media and second are not duplicated.
    """
    current, snapshot = validated(current), validated(snapshot)
    present = {(b["videoIdentifier"], round(b["timestamp"])) for b in current["bookmarks"]}
    known = {b["id"] for b in current["bookmarks"]}
    tombstoned = set(current["deletedIDs"])
    added = []
    for bookmark in snapshot["bookmarks"]:
        spot = (bookmark["videoIdentifier"], round(bookmark["timestamp"]))
        if bookmark["id"] in known or spot in present:
            continue
        copy = dict(bookmark)
        if copy["id"] in tombstoned:
            copy["id"] = str(uuid.uuid4()).upper()
        added.append(copy)
        present.add(spot)
    return validated({**current, "bookmarks": current["bookmarks"] + added}), len(added)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "CueMoments/1"
    # A stalled or deliberately slow client must not hold a worker thread forever.
    timeout = 30
    store: MomentsStore = None

    def log_message(self, format, *args):
        log.debug("%s %s", self.address_string(), format % args)

    def _reply(self, status, body=None):
        data = json.dumps(body if body is not None else {}, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/healthz":
            return self._reply(200, {"ok": True})
        self._reply(404, {"error": "not found"})

    def do_POST(self):
        route = self.path.split("?")[0].rstrip("/")
        if route not in (SYNC_PATH, PROGRESS_PATH, NOTES_PATH, LISTENING_PATH):
            return self._reply(404, {"error": "not found"})
        authorization = self.headers.get("Authorization", "")
        account = self.store.account_for(authorization[7:] if authorization.startswith("Bearer ") else None)
        if account is None:
            return self._reply(401, {"error": "unknown recovery key"})
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError:
            return self._reply(411, {"error": "length required"})
        if length < 0 or length > MAX_REQUEST_BYTES:
            self.close_connection = True
            return self._reply(413, {"error": "request too large"})
        try:
            payload = json.loads(self.rfile.read(length), parse_constant=lambda _: None)
            if route == LISTENING_PATH:
                return self._reply(200, self.store.sync_listening(account, payload))
            if route == NOTES_PATH:
                return self._reply(200, self.store.sync_notes(account, payload))
            if route == PROGRESS_PATH:
                return self._reply(200, self.store.sync_progress(account, payload))
            return self._reply(200, self.store.sync(account, payload))
        except ConflictingRecord as error:
            log.warning("account %s: conflicting record %s", account[:8], error)
            return self._reply(409, {"error": "conflicting record"})
        except (InvalidData, ValueError, UnicodeDecodeError) as error:
            log.warning("account %s: invalid payload (%s)", account[:8], error)
            return self._reply(400, {"error": "invalid moments data"})


def make_server(root, host="127.0.0.1", port=8787, cert=None, key=None):
    handler = type("BoundHandler", (Handler,), {"store": MomentsStore(root)})
    server = ThreadingHTTPServer((host, port), handler)
    server.daemon_threads = True
    if cert:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        # Handshake lazily in the handler thread (under its timeout), not in the accept loop,
        # so one stalled TLS client can't block every other connection.
        server.socket = context.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
    return server


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    serve = commands.add_parser("serve")
    serve.add_argument("--root", required=True)
    serve.add_argument("--host", default="127.0.0.1")
    serve.add_argument("--port", type=int, default=8787)
    serve.add_argument("--cert")
    serve.add_argument("--key")
    listing = commands.add_parser("snapshots", help="list accounts and their recovery snapshots")
    listing.add_argument("--root", required=True)
    listing.add_argument("--account", help="key hash (or a unique prefix)")
    restore = commands.add_parser("restore", help="bring back moments from a snapshot (never removes any)")
    restore.add_argument("--root", required=True)
    restore.add_argument("--account", required=True)
    restore.add_argument("--snapshot", required=True, help="snapshot file name or path")
    new_key = commands.add_parser("new-key", help="register a recovery key and print app provisioning JSON")
    new_key.add_argument("--root", required=True)
    new_key.add_argument("--endpoint", default="https://moments.example.invalid")
    args = parser.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

    if args.command == "new-key":
        token = secrets.token_urlsafe(48)
        MomentsStore(args.root).register(token)
        # CueMomentsProvisioning.json: place in the app's Application Support to connect automatically.
        print(json.dumps({"endpoint": args.endpoint, "token": token}))
        return 0
    if args.command in ("snapshots", "restore"):
        accounts = sorted(p.name for p in (Path(args.root) / "accounts").glob("*") if p.is_dir())
        if args.account:
            accounts = [a for a in accounts if a.startswith(args.account)]
            if args.command == "restore" and len(accounts) != 1:
                parser.error("--account must match exactly one account")
        store = MomentsStore(args.root)
        if args.command == "snapshots":
            for account in accounts:
                state = store.load(account)
                print(f"{account}  {len(state['bookmarks'])} moments, {len(state['deletedIDs'])} deleted")
                for snapshot in sorted((Path(args.root) / "accounts" / account / "snapshots").glob("*.json"))[-20:]:
                    data = validated(json.loads(snapshot.read_text()))
                    print(f"    {snapshot.name}  {len(data['bookmarks'])} moments")
            return 0
        account = accounts[0]
        snapshot_path = Path(args.snapshot)
        if not snapshot_path.exists():
            snapshot_path = Path(args.root) / "accounts" / account / "snapshots" / args.snapshot
        snapshot = json.loads(snapshot_path.read_text())
        with store._lock(account):
            result, added = restored_state(store.load(account), snapshot)
            path = store._state_path(account)
            if added:
                _write_atomic(path, canonical_bytes(result))
        print(f"Restored {added} moments; devices pick them up on their next sync.")
        return 0
    if bool(args.cert) != bool(args.key):
        parser.error("--cert and --key go together")
    server = make_server(args.root, args.host, args.port, args.cert, args.key)
    log.info("serving %s on %s:%d (%s)", SYNC_PATH, args.host, args.port, "https" if args.cert else "http")
    server.serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main())
