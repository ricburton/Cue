#!/usr/bin/env python3
"""Resume delivery preparation for an explicit approved Cue selection.

Watches completed original-backup verification receipts, ingests only selected
videos, prepares Stream MP4s, server-copies audio, and atomically grows the public
catalog. Does not upload missing original masters or change access on other media.
"""
import argparse
import contextlib
import hashlib
import json
import os
from pathlib import Path
import shlex
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "infrastructure" / "media"))
from catalog import (CatalogError, atomic_json, backup_snapshot, build_plan, canonical,
                     check_public, publisher_lock, publish, read_json, stores_from_config)
from stream import DEFAULT_RESERVE_BYTES, StreamAPI, StreamNeedsSpace, ingest, prepare


def reference_plan(approved, item):
    obj = next(o for o in approved["objects"] if o["key"] == item["originalKey"])
    base = {"backupVersion": 1, "items": [item], "metadata": [],
            "objects": [{k: obj[k] for k in ("key", "sha256", "byteSize", "mimeType")}]}
    version = hashlib.sha256(canonical(base)).hexdigest()
    return {**base, "version": version, "objects": [obj]}, obj


def run(args):
    for raw in Path(args.env_file).read_text().splitlines():
        line = raw.removeprefix("export ").strip()
        if line and not line.startswith("#"):
            key, value = line.split("=", 1)
            os.environ[key] = shlex.split(value)[0]
    config, approved, selection = read_json(args.config), read_json(args.originals_plan), read_json(args.selection)
    backup_snapshot(approved)
    selection_by_id = {i["id"]: i for i in selection["items"]}
    if set(selection_by_id) != {i["id"] for i in approved["items"]}:
        raise CatalogError("Approved original and delivery selections must contain exactly the same IDs")
    state = Path(args.state)
    state.mkdir(parents=True, exist_ok=True)
    primary, = stores_from_config(config, state / "public", roles=("primary",))
    backup, = stores_from_config(config, args.backup_state, roles=("backup",))
    api = None
    if not args.audio_only:
        api = StreamAPI(config["stream"]["accountID"], os.environ[config["stream"]["tokenEnv"]])
        api.request("GET", "")  # Fail promptly for bad access; never persist a signed URL.
    ready_path = state / "ready.json"
    ready = read_json(ready_path) if ready_path.exists() else {}
    report_path = state / "result.json"
    report = read_json(report_path) if report_path.exists() else {"publishedIDs": [], "complete": False}
    statuses = {}

    def status(item, message):
        if statuses.get(item["id"]) != message:
            print(item["title"], "—", message, flush=True)
            statuses[item["id"]] = message

    while True:
        for item in approved["items"]:
            if item["id"] in ready:
                continue
            if args.audio_only and item["kind"] != "audio":
                continue
            one, original = reference_plan(approved, item)
            if not backup.state_path(original["key"], "verified").exists():
                status(item, "waiting for original upload and full verification")
                continue
            backup.verify(original)
            backup.put_json_verified(f"backups/{one['version']}.json", backup_snapshot(one))
            if item["kind"] == "audio":
                entry = {**selection_by_id[item["id"]], "originalBackup": {k: original[k] for k in ("key", "sha256", "byteSize", "mimeType")},
                         "originalBackupVersion": one["version"]}
                ready[item["id"]] = entry
                status(item, "verified audio ready for server-side public copy")
            else:
                result = ingest(one, backup, api, state / "stream", public=True)
                uid = result[0]["uid"]
                video = api.request("GET", "/" + uid)
                encoding = video.get("status", {}).get("state")
                if encoding == "error":
                    raise CatalogError("Stream encoding failed for " + item["id"] + "; check provider status")
                if not video.get("readyToStream") or encoding != "ready":
                    status(item, "Stream " + str(encoding))
                    continue
                downloads = api.request("GET", "/" + uid + "/downloads")
                download = downloads.get("default", {})
                if download.get("status") != "ready":
                    marker = state / "stream" / (uid + ".download-enabled.json")
                    if not marker.exists():
                        api.request("POST", "/" + uid + "/downloads", {})
                        atomic_json(marker, {"enabled": True})
                    status(item, "Stream MP4 preparing")
                    continue
                status(item, "downloading and hashing Stream MP4")
                try:
                    entry = prepare(api, uid, state / "prepared", one,
                                    reserve_bytes=getattr(args, "reserve_gib", DEFAULT_RESERVE_BYTES // 1024**3) * 1024**3)
                except StreamNeedsSpace as error:
                    status(item, "waiting for disk space: " + str(error))
                    continue
                source = selection_by_id[item["id"]]
                for field in ("artworkPath", "artist", "title"):
                    if source.get(field):
                        entry[field] = source[field]
                ready[item["id"]] = entry
                status(item, "Stream MP4 ready")
            atomic_json(ready_path, ready)
        changed = set(ready) != set(report["publishedIDs"])
        if changed:
            selected = {"items": [ready[item["id"]] for item in approved["items"] if item["id"] in ready]}
            selection_path = state / "selection.json"
            atomic_json(selection_path, selected)
            plan = build_plan(selection_path, config["publicBaseURL"])
            atomic_json(state / "plan.json", plan)
            atomic_json(state / "catalog.json", plan["manifest"])
            # Verify external HTTP ranges before exposing a new item in the catalog.
            external = [i for i in plan["manifest"]["items"] if i.get("streamUID")]
            if external:
                check_public({"schemaVersion": 1, "version": plan["manifest"]["version"], "items": external})
            version = publish(plan, primary, backup)
            report = {"publishedIDs": list(ready), "catalogVersion": version,
                      "catalogURL": config["publicBaseURL"] + "/catalog.json", "complete": False,
                      "expectedItems": len(approved["items"]), "publishedItems": len(ready)}
            atomic_json(report_path, report)
            print("PUBLISHED", len(ready), "of", len(approved["items"]), "items:", version, flush=True)
        if len(ready) == len(approved["items"]):
            plan = read_json(state / "plan.json")
            check_public(plan["manifest"])
            report["complete"] = True
            atomic_json(report_path, report)
            print("All approved public items prepared, published and range-verified", flush=True)
            return
        if args.once:
            return
        time.sleep(args.interval)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", required=True)
    parser.add_argument("--env-file", required=True)
    parser.add_argument("--originals-plan", required=True)
    parser.add_argument("--selection", required=True)
    parser.add_argument("--backup-state", required=True)
    parser.add_argument("--state", default=".media-state/delivery")
    parser.add_argument("--interval", type=int, default=30)
    parser.add_argument("--once", action="store_true")
    parser.add_argument("--reserve-gib", type=int, default=20,
                        help="Free disk space to retain during Stream MP4 staging (default: 20 GiB)")
    parser.add_argument("--audio-only", action="store_true",
                        help="Publish verified audio without Stream access; retain existing video entries and the full selection's completion count")
    args = parser.parse_args()
    if not 10 <= args.interval <= 60:
        parser.error("interval must be between 10 and 60 seconds")
    if args.reserve_gib < 0:
        parser.error("reserve-gib must be non-negative")
    with publisher_lock(args.state):
        run(args)


if __name__ == "__main__":
    main()
