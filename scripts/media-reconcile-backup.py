#!/usr/bin/env python3
"""Execute/review the private original backup without exposing environment secrets."""
import argparse
import contextlib
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shlex
import stat
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "infrastructure" / "media"))
from catalog import (CatalogError, atomic_json, backup_originals, backup_snapshot,
                     publisher_lock, read_json, stores_from_config)


def load_credentials(path):
    path = Path(path)
    if stat.S_IMODE(path.stat().st_mode) & 0o077:
        raise CatalogError("Credential file must be readable only by its owner")
    values = {}
    for line in path.read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].lstrip()
        name, separator, encoded = line.partition("=")
        if not separator or not name.startswith("CUE_R2_"):
            continue
        pieces = shlex.split(encoded, comments=True)
        if len(pieces) != 1:
            raise CatalogError("Invalid credential assignment")
        values[name] = pieces[0]
    for name in ("CUE_R2_ACCESS_KEY_ID", "CUE_R2_SECRET_ACCESS_KEY"):
        if not values.get(name):
            raise CatalogError("Required R2 credential variable is missing")
    os.environ.update(values)
    return values


def progress(plan, config, state):
    spec = config["backup"]
    scope = hashlib.sha256((spec["endpointURL"] + "/" + spec["bucket"]).encode()).hexdigest()[:24]
    verified, in_progress = [], []
    for obj in plan["objects"]:
        base = Path(state) / scope / hashlib.sha256(obj["key"].encode()).hexdigest()
        receipt = Path(str(base) + ".verified.json")
        if receipt.exists():
            value = read_json(receipt)
            if value.get("sha256") == obj["sha256"] and value.get("byteSize") == obj["byteSize"]:
                verified.append(obj)
                continue
        journal = Path(str(base) + ".upload.json")
        if journal.exists():
            value = read_json(journal)
            parts = value.get("parts", {})
            sent = sum(min(value["partSize"], obj["byteSize"] - (int(part) - 1) * value["partSize"]) for part in parts)
            in_progress.append({"key": obj["key"], "uploadedParts": len(parts), "uploadedBytes": sent, "totalBytes": obj["byteSize"]})
    return {"version": plan["version"], "verifiedObjects": len(verified), "plannedObjects": len(plan["objects"]),
            "verifiedBytes": sum(obj["byteSize"] for obj in verified), "plannedBytes": plan["estimatedBytes"],
            "verifiedKeys": [obj["key"] for obj in verified], "inProgress": in_progress,
            "proof": "Local receipts of completed full-cloud-readback SHA256; current cloud HEAD rechecked on backup resume."}


def restore_one(store, version, output, key=None):
    response = store.client.get_object(Bucket=store.bucket, Key=f"backups/{version}.json")
    with contextlib.closing(response["Body"]) as body:
        data = body.read(8 * 1024 * 1024 + 1)
    if len(data) > 8 * 1024 * 1024:
        raise CatalogError("Cloud backup snapshot exceeds safe size")
    snapshot = json.loads(data)
    backup_snapshot(snapshot)
    if snapshot["version"] != version:
        raise CatalogError("Cloud snapshot identity mismatch")
    candidates = [obj for obj in snapshot["objects"] if obj["key"].startswith("originals/")]
    if key:
        candidates = [obj for obj in candidates if obj["key"] == key]
    else:
        videos = [obj for obj in candidates if obj["mimeType"].startswith("video/")]
        candidates = sorted(videos or candidates, key=lambda obj: obj["byteSize"])[:1]
    if len(candidates) != 1:
        raise CatalogError("Choose one original key from the verified snapshot")
    obj = candidates[0]
    destination = Path(output).resolve() / obj["key"]
    if destination.exists():
        raise CatalogError("Representative restore destination already exists")
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_suffix(destination.suffix + ".partial")
    digest, size = hashlib.sha256(), 0
    response = store.client.get_object(Bucket=store.bucket, Key=obj["key"])
    with contextlib.closing(response["Body"]) as body, temporary.open("wb") as target:
        for block in iter(lambda: body.read(4 * 1024 * 1024), b""):
            target.write(block)
            digest.update(block)
            size += len(block)
        target.flush()
        os.fsync(target.fileno())
    if size != obj["byteSize"] or digest.hexdigest() != obj["sha256"]:
        temporary.unlink(missing_ok=True)
        raise CatalogError("Representative restore failed SHA256 or size verification")
    os.replace(temporary, destination)
    atomic_json(Path(output) / "cloud-snapshot.json", snapshot)
    evidence = {"verifiedAtUTC": datetime.now(timezone.utc).isoformat(), "version": version,
                "key": obj["key"], "byteSize": size, "sha256": digest.hexdigest(),
                "restoredPath": str(destination), "proof": "Full cloud object restored to a new local file and SHA256 verified"}
    atomic_json(Path(output) / "restore-evidence.json", evidence)
    return evidence


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("auth", "backup", "progress", "restore-one"))
    parser.add_argument("--credentials")
    parser.add_argument("--config", required=True)
    parser.add_argument("--state", required=True)
    parser.add_argument("--plan")
    parser.add_argument("--output")
    parser.add_argument("--key")
    args = parser.parse_args()
    credentials = {}
    try:
        config = read_json(args.config)
        plan = read_json(args.plan) if args.plan else None
        if args.command == "progress":
            print(json.dumps(progress(plan, config, args.state), indent=2))
            return
        credentials = load_credentials(args.credentials)
        store, = stores_from_config(config, args.state, roles=("backup",))
        if args.command == "auth":
            store.client.head_bucket(Bucket=store.bucket)
            response = store.client.list_objects_v2(Bucket=store.bucket, MaxKeys=1)
            print(json.dumps({"authenticated": True, "bucket": store.bucket, "firstPageObjectCount": response.get("KeyCount", 0)}))
        elif args.command == "backup":
            with publisher_lock(args.state):
                version = backup_originals(plan, store)
            evidence = {"verifiedAtUTC": datetime.now(timezone.utc).isoformat(), "bucket": store.bucket,
                        "version": version, "mediaReferences": len(plan["items"]), "objects": len(plan["objects"]),
                        "verifiedBytes": plan["estimatedBytes"], "cloudSnapshotKey": f"backups/{version}.json",
                        "proof": "Every planned object verified by full cloud readback SHA256 before immutable snapshot publication"}
            if args.output:
                atomic_json(args.output, evidence)
            print(json.dumps(evidence, indent=2), flush=True)
        else:
            print(json.dumps(restore_one(store, plan["version"], args.output, args.key), indent=2))
    except Exception as error:
        message = str(error)
        for value in credentials.values():
            message = message.replace(value, "[redacted]")
        raise SystemExit("Cue private backup: " + message) from None


if __name__ == "__main__":
    main()
