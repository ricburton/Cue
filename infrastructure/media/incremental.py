"""Sequential private backups; no source deletion, optional verified iCloud cleanup."""
import hashlib
import math
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess

from catalog import (CatalogError, ID, MIB, SHA, PRIVATE_FORMATS, atomic_json,
                     backup_snapshot, build_backup_plan, canonical, error_code,
                     object_spec, read_json)

DATALESS = 0x40000000  # Darwin SF_DATALESS; stat metadata does not hydrate a file.


class NeedsSpace(CatalogError):
    def __init__(self, path, free, required, reserve, transient_margin=0,
                 source_admission=0):
        super().__init__("Disk reserve would be breached; no further source was opened")
        self.details = {"path": str(path), "freeBytes": free, "requiredFreeBytes": required,
                        "reserveBytes": reserve, "transientMarginBytes": transient_margin,
                        "sourceAdmissionBytes": source_admission}


def validate_space_bytes(value, label):
    if (isinstance(value, bool) or not isinstance(value, (int, float))
            or (isinstance(value, float) and not math.isfinite(value)) or value < 0):
        raise CatalogError(label + " must be finite and not negative")


def load_credentials(path, names):
    """Read only requested CUE variables, without following a credential symlink."""
    if not names or any(not re.fullmatch(r"CUE_[A-Z0-9_]+", n) for n in names):
        raise CatalogError("Backup credential variable names must use the CUE_ prefix")
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd) as source:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
            raise CatalogError("Credential file must be a regular, current-owner-only file")
        if info.st_size > 65_536:
            raise CatalogError("Credential file is unexpectedly large")
        values = {}
        for raw in source.read(65_537).splitlines():
            line = raw.strip().removeprefix("export ").strip()
            name, separator, encoded = line.partition("=")
            if not separator or name not in names:
                continue
            try:
                pieces = shlex.split(encoded, comments=True)
            except ValueError as error:
                raise CatalogError("Invalid credential assignment") from error
            if len(pieces) != 1 or not pieces[0]:
                raise CatalogError("Invalid credential assignment")
            values[name] = pieces[0]
        if set(values) != set(names):
            raise CatalogError("Required backup credentials are missing from the owner-only file")
    os.environ.update(values)


def check_space(path, reserve, usage=shutil.disk_usage, hydrating=False,
                transient_margin_bytes=0):
    """Admit a source with headroom, or guard an already admitted hydration.

    Actual free space already reflects resident allocations. Only an online-only
    source needs its full logical size admitted; once reading starts, do not
    charge that size again. The transient margin is admission headroom, while
    the reserve remains the floor throughout the synchronous hydration. Neither
    flags nor provider cache metadata imply physical space has been reclaimed.
    """
    validate_space_bytes(reserve, "Disk reserve")
    validate_space_bytes(transient_margin_bytes, "Transient admission margin")
    info = Path(path).stat()
    if not stat.S_ISREG(info.st_mode) or info.st_size <= 0:
        raise CatalogError("Selected source must be a non-empty regular file")
    free = usage(path).free
    dataless = bool(getattr(info, "st_flags", 0) & DATALESS)
    source_admission = info.st_size if dataless and not hydrating else 0
    margin = transient_margin_bytes if not hydrating else 0
    required = reserve + source_admission + margin
    if free < required:
        raise NeedsSpace(path, free, required, reserve, margin, source_admission)
    return dataless


def hydrate_source(path, reserve, usage=shutil.disk_usage):
    """A synchronous provider-backed read completes before advancing to another file.

    The full logical size plus reserve is checked before opening. No asynchronous
    bulk download is requested. Concurrent unrelated disk users can still consume
    space, so check the reserve again while reading and after completion.
    """
    check_space(path, reserve, usage)
    with open(path, "rb") as source:
        while source.read(4 * MIB):
            check_space(path, reserve, usage, hydrating=True)
    check_space(path, reserve, usage, hydrating=True)
    if getattr(Path(path).stat(), "st_flags", 0) & DATALESS:
        raise CatalogError("Source remains dataless after reading; retry this source before advancing")


def merge_snapshots(plans):
    """Merge portable recovery references, rejecting collisions and local-path fields."""
    items, metadata, objects = {}, {}, {}

    def add(target, key, value):
        if key in target and target[key] != value:
            raise CatalogError("Conflicting recovery identity: " + key)
        target[key] = value

    for plan in plans:
        snapshot = backup_snapshot(plan)
        for obj in snapshot["objects"]:
            key = obj["key"]
            if not re.fullmatch(r"(originals|metadata)/[a-f0-9]{64}\.[a-z0-9]{1,12}", key) or not SHA.fullmatch(obj["sha256"]) or key.split("/")[1].split(".")[0] != obj["sha256"]:
                raise CatalogError("Invalid private recovery object identity")
            if type(obj["byteSize"]) is not int or obj["byteSize"] <= 0:
                raise CatalogError("Invalid private recovery object size")
            add(objects, key, obj)
        for item in snapshot["items"]:
            if set(item) != {"id", "title", "kind", "originalKey", "originalFilename"} or not ID.fullmatch(item["id"]):
                raise CatalogError("Unexpected original recovery metadata fields")
            add(items, item["id"], item)
        for entry in snapshot["metadata"]:
            if set(entry) != {"name", "key"} or not ID.fullmatch(entry["name"]):
                raise CatalogError("Unexpected library recovery metadata fields")
            add(metadata, entry["name"], entry)
    references = {i["originalKey"] for i in items.values()} | {m["key"] for m in metadata.values()}
    if references != set(objects):
        raise CatalogError("Recovery snapshot contains missing or unreferenced objects")
    portable = {"backupVersion": 1, "items": list(items.values()), "metadata": list(metadata.values()),
                "objects": list(objects.values())}
    return {**portable, "version": hashlib.sha256(canonical(portable)).hexdigest()}


def selection_units(path):
    path = Path(path).resolve()
    selection = read_json(path)
    units, seen = [], set()
    for category in ("items", "metadata"):
        for entry in selection.get(category, []):
            name = entry.get("id" if category == "items" else "name", "")
            key = category + ":" + name
            if not ID.fullmatch(name) or key in seen:
                raise CatalogError("Explicit selection needs unique stable IDs and metadata names")
            seen.add(key)
            entry = dict(entry)
            entry["path"] = str((path.parent / entry["path"]).resolve())
            if "expectedByteSize" in entry and (type(entry["expectedByteSize"]) is not int or entry["expectedByteSize"] <= 0):
                raise CatalogError("Expected source size must be a positive integer")
            if entry.get("provider", "local") not in ("icloud", "dropbox", "local"):
                raise CatalogError("Source provider must be icloud, dropbox or local")
            ext = entry.get("fileExtension", Path(entry["path"]).suffix.lower().lstrip("."))
            if category == "items":
                kind, mime = PRIVATE_FORMATS.get(ext, (None, None))
                if kind != entry.get("kind") or entry.get("mimeType", mime) != mime or not entry.get("title"):
                    raise CatalogError("Unsupported private original selection")
            elif ext not in ("json", "plist"):
                raise CatalogError("Metadata must be explicitly sanitized JSON/plist")
            units.append({"key": key, "category": category, "entry": entry})
    if not units:
        raise CatalogError("An explicit nonempty private selection is required")
    return units


def run(selection_path, backup, state, reserve_bytes, base_plans=(),
        usage=shutil.disk_usage, hydrate=hydrate_source, icloud_cache_helper=None,
        pause_request_path=None, transient_margin_bytes=0, max_new_sources=None):
    """Resume the same selection, stopping only at a safe source boundary.

    A request file pauses even before final aggregation and remains untouched.
    A new-source limit excludes completed journal entries and allows aggregation
    when no source remains. Neither option changes the selection fingerprint.
    """
    validate_space_bytes(reserve_bytes, "Disk reserve")
    validate_space_bytes(transient_margin_bytes, "Transient admission margin")
    if max_new_sources is not None and (type(max_new_sources) is not int or max_new_sources <= 0):
        raise CatalogError("New source limit must be a positive integer")
    units = selection_units(selection_path)
    base = merge_snapshots(base_plans) if base_plans else None
    fingerprint = hashlib.sha256(canonical({"units": units, "baseVersion": base["version"] if base else None,
                                           "bucket": backup.bucket, "endpoint": backup.endpoint})).hexdigest()
    state = Path(state)
    state.mkdir(parents=True, exist_ok=True)
    journal_path = state / "journal.json"
    journal = read_json(journal_path) if journal_path.exists() else {
        "schemaVersion": 1, "selectionVersion": fingerprint, "completed": {}, "complete": False}
    if journal.get("schemaVersion") != 1 or journal.get("selectionVersion") != fingerprint:
        raise CatalogError("Selection, base plan or backup store changed; use a separate run directory")
    pause_request_path = Path(pause_request_path).absolute() if pause_request_path is not None else None

    def report(status, **details):
        journal.update(status=status, complete=status == "complete", **details)
        atomic_json(journal_path, journal)
        atomic_json(state / "result.json", {"status": status, "complete": journal["complete"],
                    "selectedSources": len(units), "verifiedSources": len(journal["completed"]), **details})

    def next_source():
        return next((u["key"] for u in units if u["key"] not in journal["completed"]), None)

    def pause_requested():
        if pause_request_path is None:
            return False
        try:
            pause_request_path.lstat()
        except FileNotFoundError:
            return False
        # Presence alone requests a pause. Never read, modify, or remove the
        # request; the operator must remove it deliberately before resuming.
        report("paused", activeSource=None, pauseReason="request-file",
               pauseRequestPath=str(pause_request_path), nextSource=next_source())
        return True

    snapshots = [base] if base else []
    newly_verified = 0
    try:
        if pause_requested():
            return read_json(state / "result.json")
        report("verifying-base")
        if base:
            for obj in base["objects"]:
                backup.verify(obj)  # Never stat, hash or hydrate base local source paths.
        for unit in units:
            if pause_requested():
                return read_json(state / "result.json")
            key, entry = unit["key"], unit["entry"]
            was_completed = key in journal["completed"]
            stem = hashlib.sha256(key.encode()).hexdigest()
            plan_path = state / "plans" / (stem + ".json")
            source_state_path = state / "sources" / (stem + ".json")
            source_admitted = False
            report("preparing", activeSource=key)
            if plan_path.exists():
                plan = read_json(plan_path)
                backup_snapshot(plan)
            else:
                if key in journal["completed"]:
                    raise CatalogError("Completed source is missing its local recovery plan")
                path = Path(entry["path"])
                if "expectedByteSize" in entry and path.stat().st_size != entry["expectedByteSize"]:
                    raise CatalogError("Source logical size differs from the explicitly selected inventory")
                if not source_state_path.exists():
                    initial = path.stat()
                    atomic_json(source_state_path, {"sourcePath": str(path),
                        "wasDataless": bool(getattr(initial, "st_flags", 0) & DATALESS),
                        "initialSourceIdentity": {"bytes": initial.st_size, "inode": initial.st_ino,
                                                  "mtimeNS": initial.st_mtime_ns}})
                initial_identity = read_json(source_state_path)["initialSourceIdentity"]

                def require_same_source():
                    current = path.stat()
                    if {"bytes": current.st_size, "inode": current.st_ino, "mtimeNS": current.st_mtime_ns} != initial_identity:
                        raise CatalogError("Source identity changed while hydration was pending; use a new explicit run")

                require_same_source()
                dataless = check_space(path, reserve_bytes, usage,
                                       transient_margin_bytes=transient_margin_bytes)
                source_admitted = True
                if dataless:
                    report("hydrating", activeSource=key)
                    hydrate(path, reserve_bytes, usage)
                require_same_source()
                if check_space(path, reserve_bytes, usage, hydrating=True):
                    raise CatalogError("Source is dataless after admission; retry before hashing")
                report("hashing", activeSource=key)
                if unit["category"] == "items":
                    source_selection = state / "selections" / (stem + ".json")
                    atomic_json(source_selection, {"items": [entry]})
                    plan = build_backup_plan(source_selection)
                else:
                    mime = "application/json" if path.suffix.lower() == ".json" else "application/x-plist"
                    obj = object_spec(path, "metadata", mime)
                    portable = {"backupVersion": 1, "items": [], "metadata": [{"name": entry["name"], "key": obj["key"]}],
                                "objects": [{k: obj[k] for k in ("key", "sha256", "byteSize", "mimeType")}]}
                    plan = {**portable, "version": hashlib.sha256(canonical(portable)).hexdigest(), "objects": [obj]}
                obj = plan["objects"][0]
                source_state = read_json(source_state_path)
                source_state.update(sha256=obj["sha256"], sourceIdentity=obj["identity"],
                                    sourceModificationTime=obj["identity"]["mtimeNS"] / 1e9,
                                    sourceInode=obj["identity"]["inode"])
                atomic_json(source_state_path, source_state)
                atomic_json(plan_path, plan)
            # Reject a conflicting merge before uploading this source.
            merge_snapshots(snapshots + [plan])
            report("uploading", activeSource=key)
            for obj in plan["objects"]:
                if key in journal["completed"] or backup.head(obj["key"]):
                    backup.verify(obj)  # Reuse only HEAD-pinned full-readback receipts.
                else:
                    path = Path(obj["path"])
                    if check_space(path, reserve_bytes, usage, hydrating=source_admitted,
                                   transient_margin_bytes=transient_margin_bytes):
                        raise CatalogError("An unfinished upload's planned source became dataless; restore its source identity before resuming")
                    backup.upload(obj)  # New objects always get a full SHA256 readback.
            snapshot = backup_snapshot(plan)
            backup.put_json_verified("backups/" + snapshot["version"] + ".json", snapshot)
            journal["completed"][key] = snapshot["version"]
            snapshots.append(snapshot)
            report("verified", activeSource=key)
            print("Private source verified:", key, flush=True)
            if icloud_cache_helper and entry.get("provider") == "icloud" and source_state_path.exists() and read_json(source_state_path)["wasDataless"]:
                if not journal.get("cacheCleanup", {}).get(key):
                    obj = plan["objects"][0]
                    backup.verify(obj)
                    subprocess.run([str(icloud_cache_helper), "--restore-online-only", entry["path"],
                                    str(source_state_path), str(backup.state_path(obj["key"], "verified"))],
                                   check=True, capture_output=True, text=True)
                    journal.setdefault("cacheCleanup", {})[key] = "requested-after-verified-snapshot"
                    report("verified", activeSource=key)
            # This boundary is deliberately after full object verification, the
            # immutable source snapshot, and eligible cache handling. It also
            # applies after the final source, before aggregate verification.
            if pause_requested():
                return read_json(state / "result.json")
            if not was_completed:
                newly_verified += 1
            if max_new_sources is not None and newly_verified >= max_new_sources and next_source() is not None:
                report("paused", activeSource=None, pauseReason="source-limit",
                       nextSource=next_source(), newlyVerifiedSources=newly_verified,
                       maxNewSources=max_new_sources)
                return read_json(state / "result.json")
        report("verifying-aggregate")
        aggregate = merge_snapshots(snapshots)
        for obj in aggregate["objects"]:
            backup.verify(obj)
        backup.put_json_verified("backups/" + aggregate["version"] + ".json", aggregate)
        atomic_json(state / "aggregate-snapshot.json", aggregate)
        report("complete", aggregateVersion=aggregate["version"], objectCount=len(aggregate["objects"]))
        return read_json(state / "result.json")
    except NeedsSpace as error:
        report("needs-space", **error.details)
        return read_json(state / "result.json")
    except Exception as error:
        # Provider exception strings can contain request details; never persist them.
        report("failed", errorType=type(error).__name__, errorCode=error_code(error))
        raise
