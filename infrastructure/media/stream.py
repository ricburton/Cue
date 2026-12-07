"""Cloudflare Stream control-plane helpers; originals are first verified in R2.

Never persist/log signed source URLs or provider tokens. Encoding is asynchronous:
ingest/status/prepare are separate bounded operations, not a forever-polling job.
"""
import argparse
import contextlib
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from catalog import (CatalogError, MIB, atomic_json, backup_snapshot, canonical, digest_file,
                     https_url, read_json, stores_from_config, publisher_lock, tls_context)

DEFAULT_RESERVE_BYTES = 20 * 1024**3


class StreamNeedsSpace(CatalogError):
    """Retryable local staging failure; no prepared item was produced."""
    def __init__(self, free, remaining, reserve):
        super().__init__(f"Stream staging needs {remaining + reserve} free bytes "
                         f"({free} available; {reserve} reserved)")
        self.free_bytes, self.remaining_bytes, self.reserve_bytes = free, remaining, reserve


def check_staging_space(output, remaining, reserve):
    free = shutil.disk_usage(output).free
    if free < remaining + reserve:
        raise StreamNeedsSpace(free, remaining, reserve)


class StreamAPI:
    def __init__(self, account, token):
        if not re.fullmatch(r"[a-f0-9]{32}", account):
            raise CatalogError("Invalid Cloudflare account ID")
        self.base = f"https://api.cloudflare.com/client/v4/accounts/{account}/stream"
        self.token = token

    def request(self, method, path="", payload=None):
        data = canonical(payload) if payload is not None else None
        req = Request(self.base + path, data=data, method=method,
                      headers={"Authorization": "Bearer " + self.token, "Content-Type": "application/json", "User-Agent": "CueMediaPublisher/1.0"})
        try:
            with urlopen(req, timeout=60, context=tls_context()) as response:
                result = json.load(response)
        except HTTPError as error:
            # Provider errors can include the signed source URL; do not echo bodies.
            try:
                response = json.loads(error.read())
                codes = ",".join(str(e.get("code", "unknown")) for e in response.get("errors", []))
            except (ValueError, TypeError):
                codes = "unavailable"
            raise CatalogError(f"Cloudflare Stream returned HTTP {error.code} (codes {codes}); no request credentials were logged") from None
        if not result.get("success"):
            codes = [str(e.get("code", "unknown")) for e in result.get("errors", [])]
            raise CatalogError("Cloudflare Stream request failed (codes " + ",".join(codes) + ")")
        return result["result"]


def sanitize_status(video, downloads=None):
    result = {key: video.get(key) for key in ("uid", "readyToStream", "duration", "size", "requireSignedURLs")}
    result["status"] = {k: video.get("status", {}).get(k) for k in ("state", "pctComplete", "errorReasonCode")}
    result["playback"] = video.get("playback", {})
    if downloads:
        result["downloads"] = downloads
    return result


def find_existing(api, sha):
    # Account search prevents duplicate ingestion after a response was lost. Fail
    # closed on ambiguity instead of silently creating another billable asset.
    found = api.request("GET", "?" + urlencode({"search": "cue-" + sha}))
    exact = [v for v in found if v.get("meta", {}).get("cueOriginalSHA256") == sha]
    if len(exact) > 1:
        raise CatalogError("Multiple Stream assets match this original; reconcile before retrying")
    return exact[0] if exact else None


def ingest(plan, backup, api, state, public=False, only_ids=None):
    backup_snapshot(plan)
    objects = {o["key"]: o for o in plan["objects"]}
    results = []
    for item in plan["items"]:
        if item["kind"] != "video":
            continue
        if only_ids is not None and item["id"] not in only_ids:
            continue
        obj = objects[item["originalKey"]]
        if obj["byteSize"] > 30 * 1_000_000_000:
            raise CatalogError("Stream input exceeds its 30 GB limit: " + item["id"])
        backup.verify(obj)
        record_path = Path(state) / "stream" / (obj["sha256"] + ".json")
        record = read_json(record_path) if record_path.exists() else None
        if record and record.get("uid"):
            video = api.request("GET", "/" + record["uid"])
        else:
            video = find_existing(api, obj["sha256"])
            if video is None:
                # An uncertain POST must be reconciled, not retried blindly.
                if record and record.get("requestStarted"):
                    raise CatalogError("Prior Stream ingestion response was lost. No matching asset is visible yet; check account before clearing this local record")
                atomic_json(record_path, {"requestStarted": True, "originalSHA256": obj["sha256"], "itemID": item["id"]})
                url = backup.client.generate_presigned_url("get_object", Params={"Bucket": backup.bucket, "Key": obj["key"]}, ExpiresIn=3600)
                video = api.request("POST", "/copy", {"url": url, "requireSignedURLs": not public,
                    "meta": {"name": "cue-" + obj["sha256"], "title": item["title"],
                             "cueItemID": item["id"], "cueOriginalSHA256": obj["sha256"]}})
            record = {"uid": video["uid"], "originalKey": obj["key"], "originalSHA256": obj["sha256"], "itemID": item["id"], "title": item["title"]}
            atomic_json(record_path, record)
        results.append(sanitize_status(video))
    return results


def prepare(api, uid, output, originals_plan=None, *, reserve_bytes=DEFAULT_RESERVE_BYTES):
    """Download a READY public encode once, pinning identity for publication."""
    if type(reserve_bytes) is not int or reserve_bytes < 0:
        raise CatalogError("Stream staging reserve must be a non-negative byte count")
    video = api.request("GET", "/" + uid)
    if not video.get("readyToStream") or video.get("status", {}).get("state") != "ready":
        raise CatalogError("Stream video is still processing; use status and retry after ready")
    if video.get("requireSignedURLs"):
        raise CatalogError("Video is private. Publish access explicitly only for items selected for the public app catalog")
    downloads = api.request("GET", "/" + uid + "/downloads")
    download = downloads.get("default", {})
    if download.get("status") != "ready":
        raise CatalogError("MP4 download is not ready. Run enable-download once, then check status")
    url = download["url"]
    if not https_url(url):
        raise CatalogError("Unexpected non-HTTPS or expiring download URL")
    output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    path = output / (uid + ".mp4")
    receipt_path = output / (uid + ".json")
    with urlopen(Request(url, method="HEAD", headers={"Accept-Encoding": "identity", "User-Agent": "CueMediaPublisher/1.0"}), timeout=30, context=tls_context()) as response:
        etag = response.headers.get("ETag")
        size = int(response.headers.get("Content-Length", -1))
        if not etag or size <= 0:
            raise CatalogError("Stream MP4 must expose a stable ETag and Content-Length")
    if path.exists():
        if not receipt_path.exists():
            raise CatalogError("Existing MP4 has no verification receipt; use a new output directory")
        receipt = read_json(receipt_path)
        if receipt.get("deliveryETag") != etag or receipt.get("byteSize") != size or digest_file(path) != receipt.get("sha256"):
            raise CatalogError("Prepared MP4 changed; use a new directory and version")
        return receipt
    partial = path.with_suffix(".mp4.partial")
    # Only generated staging is discarded. User originals are never touched.
    # Restart an interrupted preparation at byte zero, with a fresh ETag check.
    partial.unlink(missing_ok=True)
    receipt_path.unlink(missing_ok=True)  # An old receipt without its MP4 is unusable.
    check_staging_space(output, size, reserve_bytes)
    digest, count = hashlib.sha256(), 0
    try:
        with urlopen(Request(url, headers={"If-Match": etag, "Accept-Encoding": "identity", "User-Agent": "CueMediaPublisher/1.0"}), timeout=60, context=tls_context()) as response, partial.open("wb", buffering=0) as dest:
            if response.headers.get("ETag") != etag or int(response.headers.get("Content-Length", -1)) != size:
                raise CatalogError("Stream representation changed while downloading")
            for block in iter(lambda: response.read(4 * MIB), b""):
                if count + len(block) > size:
                    raise CatalogError("Stream MP4 exceeded its declared byte size")
                # Account for the whole remaining file, including this block.
                # Recheck after network reads in case another job consumed space.
                check_staging_space(output, size - count, reserve_bytes)
                if dest.write(block) != len(block):
                    raise CatalogError("Incomplete local Stream MP4 write; retry")
                count += len(block)
                digest.update(block)
            dest.flush()
            os.fsync(dest.fileno())
        if count != size:
            raise CatalogError("Incomplete prepared Stream MP4; retry")
        check_staging_space(output, 0, reserve_bytes)
    except BaseException:
        partial.unlink(missing_ok=True)
        raise
    receipt = {"path": str(path), "kind": "video", "id": video.get("meta", {}).get("cueItemID", uid),
               "title": video.get("meta", {}).get("title", "Cue video"), "deliveryURL": url,
               "deliveryETag": etag, "byteSize": size, "sha256": digest.hexdigest(),
               "streamUID": uid, "streamHLSURL": video.get("playback", {}).get("hls")}
    if originals_plan:
        backup_snapshot(originals_plan)
        sha = video.get("meta", {}).get("cueOriginalSHA256")
        masters = [o for o in originals_plan["objects"] if o["sha256"] == sha and o["key"].startswith("originals/")]
        if len(masters) != 1:
            raise CatalogError("Cannot match Stream encode to the verified original inventory")
        receipt["originalBackup"] = {k: masters[0][k] for k in ("key", "sha256", "byteSize", "mimeType")}
        receipt["originalBackupVersion"] = originals_plan["version"]
    os.replace(partial, path)
    atomic_json(receipt_path, receipt)
    return receipt


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", required=True)
    parser.add_argument("--state", default="build/cue-media/state")
    sub = parser.add_subparsers(dest="command", required=True)
    ingestion = sub.add_parser("ingest", help="Create Stream encodes from verified private originals")
    ingestion.add_argument("originals_plan")
    ingestion.add_argument("--public", action="store_true", help="Make resulting Stream encodes publicly accessible; originals remain private")
    ingestion.add_argument("--only-id", action="append", help="Ingest only this stable item ID; repeat for selected items")
    for action in ("status", "enable-download", "publish-access", "prepare"):
        command = sub.add_parser(action)
        command.add_argument("uid")
        if action == "prepare":
            command.add_argument("--output", required=True)
            command.add_argument("--originals-plan", help="Reference exact backed-up master; avoid storing another encoded copy in R2")
            command.add_argument("--reserve-gib", type=int, default=20,
                                 help="Free disk space to retain during MP4 staging (default: 20 GiB)")
    args = parser.parse_args()
    try:
        config = read_json(args.config)
        setting = config["stream"]
        token = os.environ.get(setting["tokenEnv"])
        if not token:
            raise CatalogError("Missing Stream API token environment variable " + setting["tokenEnv"])
        api = StreamAPI(setting["accountID"], token)
        if args.command == "ingest":
            with publisher_lock(args.state):
                backup, = stores_from_config(config, args.state, roles=("backup",))
                result = ingest(read_json(args.originals_plan), backup, api, args.state, args.public, set(args.only_id) if args.only_id else None)
        else:
            if not re.fullmatch(r"[a-f0-9]{32}", args.uid):
                raise CatalogError("Invalid Stream UID")
            if args.command == "status":
                video = api.request("GET", "/" + args.uid)
                downloads = api.request("GET", "/" + args.uid + "/downloads")
                result = sanitize_status(video, downloads)
            elif args.command == "enable-download":
                result = api.request("POST", "/" + args.uid + "/downloads", {})
            elif args.command == "publish-access":
                result = sanitize_status(api.request("POST", "/" + args.uid, {"requireSignedURLs": False}))
            else:
                result = prepare(api, args.uid, args.output, read_json(args.originals_plan) if args.originals_plan else None,
                                 reserve_bytes=args.reserve_gib * 1024**3)
        print(json.dumps(result, indent=2))
    except (CatalogError, OSError, ValueError, KeyError) as error:
        parser.exit(1, f"Cue Stream: {error}\n")


if __name__ == "__main__":
    main()
