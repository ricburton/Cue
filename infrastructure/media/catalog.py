"""Cue's file-first catalog publisher. No application server is in the media path.

Local planning and tests use only Python's standard library. boto3 is imported
only for explicit provider operations. Never put credentials into plans/config.
"""
from __future__ import annotations

import argparse
import base64
import concurrent.futures
import contextlib
import fcntl
import hashlib
import json
import math
import mimetypes
import os
from pathlib import Path
import re
import shutil
import ssl
import struct
import subprocess
import sys
import tempfile
from urllib.parse import urlparse
from urllib.request import Request, urlopen

MIB = 1024 * 1024
IMMUTABLE = "public, max-age=31536000, immutable, no-transform"
CATALOG_CACHE = "no-cache, max-age=0, must-revalidate, no-transform"
ID = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
SHA = re.compile(r"^[a-f0-9]{64}$")
FORMATS = {
    "mp4": ("video", "video/mp4"), "mov": ("video", "video/quicktime"),
    "m4v": ("video", "video/mp4"), "mp3": ("audio", "audio/mpeg"),
    "m4a": ("audio", "audio/mp4"), "aac": ("audio", "audio/aac"),
    "wav": ("audio", "audio/wav"), "aif": ("audio", "audio/aiff"),
    "aiff": ("audio", "audio/aiff"), "caf": ("audio", "audio/x-caf"),
    "flac": ("audio", "audio/flac"),
}
PRIVATE_FORMATS = {**FORMATS, "mkv": ("video", "video/x-matroska")}


class CatalogError(ValueError):
    pass


def tls_context():
    """Keep certificate verification on when python.org macOS lacks its CA symlink."""
    paths = ssl.get_default_verify_paths()
    system_bundle = Path("/etc/ssl/cert.pem")
    if paths.cafile is None and system_bundle.is_file() and not os.environ.get("SSL_CERT_FILE"):
        return ssl.create_default_context(cafile=str(system_bundle))
    return ssl.create_default_context()


def canonical(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")


def atomic_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix=".cue-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as out:
            out.write(canonical(value) + b"\n")
            out.flush()
            os.fsync(out.fileno())
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def read_json(path):
    return json.loads(Path(path).read_text())


def identity(path):
    stat = Path(path).stat()
    return {"device": stat.st_dev, "inode": stat.st_ino, "bytes": stat.st_size,
            "mtimeNS": stat.st_mtime_ns, "ctimeNS": stat.st_ctime_ns}


def digest_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as source:
        for chunk in iter(lambda: source.read(4 * MIB), b""):
            digest.update(chunk)
    return digest.hexdigest()


def https_url(value, allow_local=False):
    if not isinstance(value, str):
        return False
    parsed = urlparse(value)
    secure = parsed.scheme == "https"
    local = allow_local and parsed.scheme == "http" and parsed.hostname in ("127.0.0.1", "localhost", "::1")
    return bool((secure or local) and parsed.hostname and not parsed.username and not parsed.password
                and not parsed.query and not parsed.fragment)


def manifest_version(items):
    return hashlib.sha256(canonical({"schemaVersion": 1, "items": items})).hexdigest()


def validate_manifest(manifest, allow_local=False):
    if not isinstance(manifest, dict) or manifest.get("schemaVersion") != 1:
        raise CatalogError("Expected schemaVersion 1")
    items = manifest.get("items")
    if not isinstance(items, list) or not items:
        raise CatalogError("Catalog must contain at least one explicitly selected item")
    if not isinstance(manifest.get("version"), str) or not manifest["version"]:
        raise CatalogError("Catalog version is required")
    seen = set()
    for item in items:
        if not isinstance(item, dict) or not isinstance(item.get("id"), str) or not ID.fullmatch(item["id"]):
            raise CatalogError("Every item needs a stable ASCII UUID/slug")
        if item["id"] in seen:
            raise CatalogError("Duplicate stable item ID: " + item["id"])
        seen.add(item["id"])
        for field in ("title", "mimeType", "version", "fileExtension"):
            if not isinstance(item.get(field), str) or not item[field].strip():
                raise CatalogError(f"{item['id']}: missing {field}")
        if not re.fullmatch(r"[a-z0-9]{1,12}", item["fileExtension"]):
            raise CatalogError("Invalid fileExtension")
        if item.get("kind") not in ("audio", "video"):
            raise CatalogError("kind must be audio or video")
        if type(item.get("byteSize")) is not int or not 0 < item["byteSize"] <= 5 * 1024**4:
            raise CatalogError("byteSize must be positive and at most 5 TiB")
        duration = item.get("duration")
        if type(duration) not in (float, int) or not math.isfinite(duration) or duration <= 0:
            raise CatalogError("duration must be a finite number of seconds > 0")
        if not isinstance(item.get("sha256"), str) or not SHA.fullmatch(item["sha256"]):
            raise CatalogError("sha256 must be 64 lowercase hexadecimal characters")
        for field in ("url", "artworkURL"):
            if field == "url" or field in item:
                if not https_url(item.get(field), allow_local):
                    raise CatalogError(f"{field} must be a public HTTPS URL without credentials or query tokens")
        if "streamHLSURL" in item and not https_url(item["streamHLSURL"]):
            raise CatalogError("streamHLSURL must be HTTPS")
        if "streamUID" in item and not re.fullmatch(r"[a-f0-9]{32}", item["streamUID"]):
            raise CatalogError("Invalid Cloudflare Stream UID")
        if "artist" in item and not isinstance(item["artist"], str):
            raise CatalogError("artist must be a string")
    return manifest


def mp4_faststart(path):
    """Inspect top-level ISO BMFF atoms without reading multi-GB mdat into RAM."""
    size = Path(path).stat().st_size
    moov = mdat = None
    with open(path, "rb") as file:
        offset = 0
        while offset + 8 <= size:
            file.seek(offset)
            atom_size, kind = struct.unpack(">I4s", file.read(8))
            header_size = 8
            if atom_size == 1:
                raw = file.read(8)
                if len(raw) != 8:
                    raise CatalogError("Truncated extended MP4 atom")
                atom_size = struct.unpack(">Q", raw)[0]
                header_size = 16
            elif atom_size == 0:
                atom_size = size - offset
            if atom_size < header_size or offset + atom_size > size:
                raise CatalogError("Invalid MP4 atom length")
            if kind == b"moov" and moov is None:
                moov = offset
            if kind == b"mdat" and mdat is None:
                mdat = offset
            offset += atom_size
    return moov is not None and mdat is not None and moov < mdat


def probe_media(path, kind):
    if not shutil.which("ffprobe"):
        raise CatalogError("Install ffmpeg (includes ffprobe) before planning media")
    result = subprocess.run(["ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json", str(path)],
                            check=True, capture_output=True, text=True)
    info = json.loads(result.stdout)
    streams = info.get("streams", [])
    if not any(s.get("codec_type") == kind for s in streams):
        raise CatalogError(f"{path.name} has no {kind} stream")
    # Conservative shared iOS baseline; uncommon codecs require deliberate conversion.
    for stream in streams:
        media_type, codec = stream.get("codec_type"), stream.get("codec_name")
        if media_type == "video" and not stream.get("disposition", {}).get("attached_pic"):
            if codec not in ("h264", "hevc", "mjpeg", "mpeg4", "prores"):
                raise CatalogError(f"Unsupported iOS catalog video codec: {codec}; inspect before converting")
        if media_type == "audio" and codec not in ("aac", "mp3", "alac", "flac", "ac3", "eac3") and not str(codec).startswith("pcm_"):
            raise CatalogError(f"Unsupported iOS catalog audio codec: {codec}; inspect before converting")
    duration = float(info["format"]["duration"])
    return duration


def object_spec(path, key_prefix, mime, extension=None):
    path = Path(path).resolve(strict=True)
    before = identity(path)
    if not path.is_file() or before["bytes"] <= 0:
        raise CatalogError("Selected media must be a non-empty regular file")
    sha = digest_file(path)
    if identity(path) != before:
        raise CatalogError("Source changed while hashing: " + str(path))
    ext = extension or path.suffix.lower().lstrip(".")
    if not re.fullmatch(r"[a-z0-9]{1,12}", ext):
        raise CatalogError("Use an explicit canonical fileExtension for an unusual original filename")
    return {"path": str(path), "key": f"{key_prefix}/{sha}.{ext}", "sha256": sha,
            "byteSize": before["bytes"], "mimeType": mime, "identity": before}


def build_plan(selection_path, public_base, allow_local=False, probe=probe_media):
    if not https_url(public_base, allow_local) or urlparse(public_base).path not in ("", "/"):
        raise CatalogError("publicBaseURL must be an HTTPS origin without path, query or credentials")
    selection_path = Path(selection_path).resolve()
    selection = read_json(selection_path)
    items, objects = [], {}
    for entry in selection.get("items", []):
        path = (selection_path.parent / entry["path"]).resolve(strict=True)
        before_probe = identity(path)
        ext = path.suffix.lower().lstrip(".")
        kind, mime = FORMATS.get(ext, (None, None))
        if kind != entry.get("kind"):
            raise CatalogError(f"Unsupported format/kind for {path.name}")
        duration = probe(path, kind)
        if ext in ("mp4", "mov", "m4v", "m4a") and not mp4_faststart(path):
            raise CatalogError(f"{path.name}: moov must precede mdat. Use the faststart command; it preserves originals")
        spec = object_spec(path, "media", mime)
        if before_probe != spec["identity"]:
            raise CatalogError("Source changed during media inspection")
        if entry.get("deliveryURL"):
            if not https_url(entry["deliveryURL"]) or not entry.get("deliveryETag"):
                raise CatalogError("External Stream delivery needs an HTTPS URL and ETag from the prepared download")
            spec.update(deliveryURL=entry["deliveryURL"], deliveryETag=entry["deliveryETag"])
        if entry.get("originalBackup"):
            spec["originalBackup"] = entry["originalBackup"]
            spec["originalBackupVersion"] = entry["originalBackupVersion"]
        objects[spec["key"]] = spec
        item = {"id": entry["id"], "kind": kind, "title": entry["title"], "duration": duration,
                "byteSize": spec["byteSize"], "sha256": spec["sha256"],
                "url": spec.get("deliveryURL", public_base.rstrip("/") + "/" + spec["key"]), "mimeType": mime,
                "fileExtension": ext, "version": spec["sha256"]}
        for field in ("streamUID", "streamHLSURL"):
            if entry.get(field):
                item[field] = entry[field]
        if entry.get("artist"):
            item["artist"] = entry["artist"]
        if entry.get("artworkPath"):
            artwork_path = (selection_path.parent / entry["artworkPath"]).resolve(strict=True)
            art_ext = artwork_path.suffix.lower()
            if art_ext not in (".png", ".jpg", ".jpeg", ".webp"):
                raise CatalogError("Use PNG, JPEG or WebP artwork")
            art = object_spec(artwork_path, "artwork", mimetypes.guess_type(artwork_path)[0])
            objects[art["key"]] = art
            item["artworkURL"] = public_base.rstrip("/") + "/" + art["key"]
        items.append(item)
    manifest = {"schemaVersion": 1, "version": manifest_version(items), "items": items}
    validate_manifest(manifest, allow_local)
    total = sum(o["byteSize"] for o in objects.values())
    return {"planVersion": 1, "publicBaseURL": public_base.rstrip("/"), "manifest": manifest,
            "objects": list(objects.values()), "estimatedBytesPerStore": total,
            "estimatedMonthlyUSD": {"r2StorageBeforeFreeTier": round(total / 1e9 * .015, 4),
                                    "b2StorageBeforeFreeTier": round(total / 1e12 * 6.95, 4)},
            "notice": "Estimate excludes retained old versions, requests, taxes and restore egress. No upload has occurred."}


def validate_plan(plan, allow_local=False, check_files=True):
    if plan.get("planVersion") != 1:
        raise CatalogError("Unsupported planVersion")
    manifest = validate_manifest(plan["manifest"], allow_local)
    if manifest["version"] != manifest_version(manifest["items"]):
        raise CatalogError("Catalog version does not match its contents")
    origin = plan["publicBaseURL"]
    if not https_url(origin, allow_local) or urlparse(origin).path:
        raise CatalogError("Invalid public origin")
    objects = {o["key"]: o for o in plan["objects"]}
    if len(objects) != len(plan["objects"]):
        raise CatalogError("Duplicate object key")
    referenced = set()
    for item in manifest["items"]:
        for field in ("url", "artworkURL"):
            if field not in item:
                continue
            prefix = origin + "/"
            if field == "url" and not item[field].startswith(prefix):
                matching = [o for o in objects.values() if o.get("deliveryURL") == item[field]]
                if len(matching) != 1 or not matching[0].get("deliveryETag"):
                    raise CatalogError("External delivery needs its exact locally verified Stream download")
                key = matching[0]["key"]
            else:
                if not item[field].startswith(prefix):
                    raise CatalogError("Artwork must belong to this public origin")
                key = item[field][len(prefix):]
            obj = objects.get(key)
            if not obj:
                raise CatalogError("Catalog references an object missing from the plan")
            referenced.add(key)
            if field == "url" and any(item[k] != obj[k] for k in ("sha256", "byteSize", "mimeType")):
                raise CatalogError("Catalog metadata differs from its object")
    if set(objects) != referenced:
        raise CatalogError("Plan contains unreferenced objects")
    for obj in objects.values():
        if not isinstance(obj.get("sha256"), str) or not SHA.fullmatch(obj["sha256"]):
            raise CatalogError("Invalid object checksum")
        expected_key = re.fullmatch(r"(media|artwork)/([a-f0-9]{64})\.([a-z0-9]{1,12})", obj["key"])
        if not expected_key or expected_key[2] != obj["sha256"]:
            raise CatalogError("Object key must contain its exact SHA256")
        if type(obj.get("byteSize")) is not int or not 0 < obj["byteSize"] <= 5 * 1024**4:
            raise CatalogError("Invalid object size")
        if obj.get("originalBackup"):
            original = obj["originalBackup"]
            if not re.fullmatch(r"originals/[a-f0-9]{64}\.[a-z0-9]{1,12}", original.get("key", "")):
                raise CatalogError("Derived delivery requires a valid private original backup reference")
            if not SHA.fullmatch(original.get("sha256", "")) or original["sha256"] not in original["key"] or not SHA.fullmatch(obj.get("originalBackupVersion", "")):
                raise CatalogError("Invalid original backup identity/version")
            if not obj.get("deliveryURL") and (original["sha256"] != obj["sha256"] or original["byteSize"] != obj["byteSize"]):
                raise CatalogError("Direct R2 delivery must match its original backup bytes")
        if check_files:
            before = identity(obj["path"])
            if before != obj["identity"] or digest_file(obj["path"]) != obj["sha256"] or identity(obj["path"]) != before:
                raise CatalogError("Source changed since planning; make a new plan")
    return plan


def error_code(error):
    return getattr(error, "response", {}).get("Error", {}).get("Code", "")


class Store:
    """Resumable, verified content-addressed S3-compatible storage."""
    def __init__(self, client, bucket, endpoint, state, part_size=64 * MIB, workers=4):
        self.client, self.bucket, self.endpoint = client, bucket, endpoint
        self.state = Path(state)
        self.part_size, self.workers = part_size, workers
        self.scope = hashlib.sha256((endpoint + "/" + bucket).encode()).hexdigest()[:24]

    def state_path(self, key, kind):
        return self.state / self.scope / (hashlib.sha256(key.encode()).hexdigest() + "." + kind + ".json")

    def head(self, key):
        try:
            return self.client.head_object(Bucket=self.bucket, Key=key)
        except Exception as error:
            if error_code(error) in ("404", "NoSuchKey", "NotFound"):
                return None
            raise

    def verification_stamp(self, obj, head):
        return {"sha256": obj["sha256"], "byteSize": obj["byteSize"],
                "etag": head["ETag"], "versionId": head.get("VersionId")}

    def verify(self, obj, force=False):
        head = self.head(obj["key"])
        if not head or head["ContentLength"] != obj["byteSize"] or head.get("Metadata", {}).get("sha256") != obj["sha256"]:
            raise CatalogError("Stored object size/checksum metadata mismatch: " + obj["key"])
        stamp = self.verification_stamp(obj, head)
        receipt = self.state_path(obj["key"], "verified")
        if not force and receipt.exists() and read_json(receipt) == stamp:
            return head
        # A metadata value is not proof of uploaded bytes. Read the complete object.
        request = {"Bucket": self.bucket, "Key": obj["key"], "IfMatch": head["ETag"]}
        if head.get("VersionId"):
            request["VersionId"] = head["VersionId"]
        response = self.client.get_object(**request)
        digest, count = hashlib.sha256(), 0
        with contextlib.closing(response["Body"]) as body:
            for chunk in iter(lambda: body.read(4 * MIB), b""):
                digest.update(chunk)
                count += len(chunk)
        if count != obj["byteSize"] or digest.hexdigest() != obj["sha256"]:
            raise CatalogError("Full readback verification failed: " + obj["key"])
        after = self.head(obj["key"])
        if not after or self.verification_stamp(obj, after) != stamp:
            raise CatalogError("Object changed during verification")
        atomic_json(receipt, stamp)
        return head

    def upload(self, obj, force_verify=False):
        existing = self.head(obj["key"])
        if existing:
            # Never overwrite a corrupt/conflicting object at an immutable URL.
            self.verify(obj, force_verify)
            return "unchanged"
        path = Path(obj["path"])
        if identity(path) != obj["identity"]:
            raise CatalogError("Source changed since plan")
        part_size = max(self.part_size, math.ceil(obj["byteSize"] / 9999 / MIB) * MIB)
        journal_path = self.state_path(obj["key"], "upload")
        journal = read_json(journal_path) if journal_path.exists() else None
        expected = {"key": obj["key"], "identity": obj["identity"], "sha256": obj["sha256"], "partSize": part_size}
        if journal and any(journal.get(k) != v for k, v in expected.items()):
            raise CatalogError("Upload journal source identity changed; abort the old upload explicitly before retrying")
        remote = {}
        if journal:
            try:
                marker = 0
                while True:
                    page = self.client.list_parts(Bucket=self.bucket, Key=obj["key"], UploadId=journal["uploadId"], PartNumberMarker=marker)
                    remote.update({str(p["PartNumber"]): p for p in page.get("Parts", [])})
                    if not page.get("IsTruncated"):
                        break
                    marker = page["NextPartNumberMarker"]
            except Exception as error:
                if error_code(error) != "NoSuchUpload":
                    raise
                journal = None  # Provider expired an unfinished upload; start afresh.
        if journal is None:
            result = self.client.create_multipart_upload(Bucket=self.bucket, Key=obj["key"],
                ContentType=obj["mimeType"], CacheControl=IMMUTABLE,
                Metadata={"sha256": obj["sha256"]})
            journal = {**expected, "uploadId": result["UploadId"], "parts": {}}
            atomic_json(journal_path, journal)
        upload_id = journal["uploadId"]
        count = math.ceil(obj["byteSize"] / part_size)
        pending = []
        for number in range(1, count + 1):
            saved, actual = journal["parts"].get(str(number)), remote.get(str(number))
            length = min(part_size, obj["byteSize"] - (number - 1) * part_size)
            if not saved or not actual or saved["ETag"] != actual["ETag"] or actual["Size"] != length:
                pending.append(number)

        def send_part(number):
            if identity(path) != obj["identity"]:
                raise CatalogError("Source changed during upload")
            with path.open("rb") as source:
                source.seek((number - 1) * part_size)
                payload = source.read(min(part_size, obj["byteSize"] - (number - 1) * part_size))
            checksum = base64.b64encode(hashlib.md5(payload).digest()).decode()
            result = self.client.upload_part(Bucket=self.bucket, Key=obj["key"], UploadId=upload_id,
                PartNumber=number, Body=payload, ContentMD5=checksum)
            return {"PartNumber": number, "ETag": result["ETag"]}

        # Limit queued futures/memory to workers; journals are updated on this thread.
        with concurrent.futures.ThreadPoolExecutor(max_workers=self.workers) as pool:
            iterator = iter(pending)
            active = {pool.submit(send_part, n) for n in [next(iterator, None) for _ in range(self.workers)] if n is not None}
            failure = None
            while active:
                done, active = concurrent.futures.wait(active, return_when=concurrent.futures.FIRST_COMPLETED)
                for future in done:
                    try:
                        part = future.result()
                        journal["parts"][str(part["PartNumber"])] = part
                        atomic_json(journal_path, journal)
                    except Exception as error:
                        failure = error
                    if failure is None:
                        number = next(iterator, None)
                        if number is not None:
                            active.add(pool.submit(send_part, number))
            if failure is not None:
                raise failure
        if identity(path) != obj["identity"]:
            raise CatalogError("Source changed before completion; incomplete upload retained for investigation")
        parts = [journal["parts"][str(n)] for n in range(1, count + 1)]
        self.client.complete_multipart_upload(Bucket=self.bucket, Key=obj["key"], UploadId=upload_id, MultipartUpload={"Parts": parts})
        journal_path.unlink(missing_ok=True)
        self.verify(obj, force=True)
        return "uploaded-and-verified"

    def put_json_verified(self, key, payload, immutable=True, condition=None):
        encoded = canonical(payload)
        spec = {"key": key, "sha256": hashlib.sha256(encoded).hexdigest(), "byteSize": len(encoded)}
        previous = self.head(key)
        if previous and previous.get("Metadata", {}).get("sha256") == spec["sha256"]:
            self.verify(spec)
            return
        if immutable and previous:
            raise CatalogError("Immutable snapshot already exists with different contents")
        kwargs = condition or {}
        self.client.put_object(Bucket=self.bucket, Key=key, Body=encoded,
            ContentType="application/json", CacheControl=IMMUTABLE if immutable else CATALOG_CACHE,
            Metadata={"sha256": spec["sha256"]}, ContentMD5=base64.b64encode(hashlib.md5(encoded).digest()).decode(), **kwargs)
        self.verify(spec, force=True)

    def copy_verified(self, obj, source_store, original):
        """Copy an already verified same-provider master without laptop re-upload."""
        if source_store.endpoint != self.endpoint or obj["byteSize"] > 5 * 1024**3:
            return self.upload(obj)
        if obj["sha256"] != original["sha256"] or obj["byteSize"] != original["byteSize"]:
            raise CatalogError("Server-side copy requires identical original bytes")
        source_head = source_store.verify(original)
        if self.head(obj["key"]):
            self.verify(obj)
            return "unchanged"
        self.client.copy_object(Bucket=self.bucket, Key=obj["key"],
            CopySource={"Bucket": source_store.bucket, "Key": original["key"]},
            CopySourceIfMatch=source_head["ETag"], MetadataDirective="REPLACE",
            Metadata={"sha256": obj["sha256"]}, ContentType=obj["mimeType"], CacheControl=IMMUTABLE)
        self.verify(obj, force=True)
        return "server-copied-and-verified"


def stores_from_config(config, state, roles=("primary", "backup")):
    try:
        import boto3
        from botocore.config import Config
    except ImportError as error:
        raise CatalogError("Install infrastructure/media/requirements.txt in a virtual environment") from error
    if "primary" in config and "backup" in config:
        if (config["primary"]["endpointURL"], config["primary"]["bucket"]) == (config["backup"]["endpointURL"], config["backup"]["bucket"]):
            raise CatalogError("Delivery and backup must use separate buckets")
    stores = []
    for role in roles:
        spec = config[role]
        if not https_url(spec["endpointURL"]):
            raise CatalogError("Provider endpoints must use HTTPS")
        envs = (spec["accessKeyEnv"], spec["secretKeyEnv"])
        if any(not os.environ.get(name) for name in envs):
            raise CatalogError(f"Missing {role} credentials; set environment variables {', '.join(envs)}")
        client = boto3.client("s3", endpoint_url=spec["endpointURL"], region_name=spec["region"],
            aws_access_key_id=os.environ[envs[0]], aws_secret_access_key=os.environ[envs[1]],
            config=Config(signature_version="s3v4", retries={"mode": "standard", "max_attempts": 8},
                          s3={"addressing_style": "path"}, request_checksum_calculation="when_required",
                          response_checksum_validation="when_required", max_pool_connections=8))
        stores.append(Store(client, spec["bucket"], spec["endpointURL"], state))
    return stores


@contextlib.contextmanager
def publisher_lock(state):
    Path(state).mkdir(parents=True, exist_ok=True)
    with open(Path(state) / "publisher.lock", "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise CatalogError("Another publisher is using this state directory") from error
        yield


def publish(plan, primary, backup, force_verify=False):
    validate_plan(plan)
    if (primary.endpoint, primary.bucket) == (backup.endpoint, backup.bucket):
        raise CatalogError("Separate backup bucket required")
    # Pin current ETag before work; conditional final PUT rejects concurrent publishers.
    current = primary.head("catalog.json")
    for obj in plan["objects"]:
        for label, store in (("backup", backup), ("primary", primary)):
            if label == "backup" and obj.get("originalBackup"):
                backup.verify(obj["originalBackup"], force_verify)
                print("original backup verified for delivery", obj["key"], flush=True)
                continue
            if label == "primary" and obj.get("deliveryURL"):
                check_external_identity(obj)
                continue
            if label == "primary" and obj.get("originalBackup") and primary.endpoint == backup.endpoint:
                print(label, obj["key"], primary.copy_verified(obj, backup, obj["originalBackup"]), flush=True)
                continue
            print(label, obj["key"], store.upload(obj, force_verify), flush=True)
    manifest = plan["manifest"]
    snapshot = {"planVersion": 1, "publicBaseURL": plan["publicBaseURL"], "manifest": manifest,
                "objects": [{k: o[k] for k in ("key", "sha256", "byteSize", "mimeType", "deliveryURL", "deliveryETag", "originalBackup", "originalBackupVersion") if k in o} for o in plan["objects"]]}
    version = manifest["version"]
    # Private recovery descriptor contains no local paths or credentials.
    backup.put_json_verified(f"snapshots/{version}.json", snapshot)
    backup.put_json_verified(f"catalogs/{version}.json", manifest)
    primary.put_json_verified(f"catalogs/{version}.json", manifest)
    condition = {"IfMatch": current["ETag"]} if current else {"IfNoneMatch": "*"}
    primary.put_json_verified("catalog.json", manifest, immutable=False, condition=condition)
    return version


def check_external_identity(obj):
    request = Request(obj["deliveryURL"], method="HEAD", headers={"Accept-Encoding": "identity", "User-Agent": "CueMediaPublisher/1.0"})
    with urlopen(request, timeout=30, context=tls_context()) as response:
        if response.headers.get("ETag") != obj["deliveryETag"] or int(response.headers.get("Content-Length", -1)) != obj["byteSize"]:
            raise CatalogError("Stream download changed since preparation; download and re-plan")
        if response.headers.get("Content-Encoding", "identity") != "identity":
            raise CatalogError("Encoded Stream download response is not byte-stable")


def build_backup_plan(selection_path):
    """Private original masters + explicit sanitized library metadata; no faststart/remux."""
    selection_path = Path(selection_path).resolve()
    selection = read_json(selection_path)
    objects, items, metadata = {}, [], []
    seen = set()
    for entry in selection.get("items", []):
        if not ID.fullmatch(entry.get("id", "")) or entry["id"] in seen:
            raise CatalogError("Original inventory needs unique stable IDs")
        seen.add(entry["id"])
        path = (selection_path.parent / entry["path"]).resolve(strict=True)
        ext = entry.get("fileExtension", path.suffix.lower().lstrip("."))
        kind, mime = PRIVATE_FORMATS.get(ext, (None, None))
        if kind != entry.get("kind"):
            raise CatalogError("Original inventory has an unsupported format/kind")
        if entry.get("mimeType", mime) != mime:
            raise CatalogError("Original inventory MIME override must match the canonical format")
        obj = object_spec(path, "originals", mime, extension=ext)
        objects[obj["key"]] = obj
        items.append({"id": entry["id"], "title": entry["title"], "kind": kind,
                      "originalKey": obj["key"], "originalFilename": path.name})
    if not items:
        raise CatalogError("No explicitly selected original media")
    for entry in selection.get("metadata", []):
        if not ID.fullmatch(entry.get("name", "")):
            raise CatalogError("Metadata snapshot needs a safe name")
        path = (selection_path.parent / entry["path"]).resolve(strict=True)
        if path.suffix.lower() not in (".json", ".plist"):
            raise CatalogError("Only explicitly sanitized JSON/plist library metadata may be backed up")
        obj = object_spec(path, "metadata", "application/json" if path.suffix.lower() == ".json" else "application/x-plist")
        objects[obj["key"]] = obj
        metadata.append({"name": entry["name"], "key": obj["key"]})
    portable = {"backupVersion": 1, "items": items, "metadata": metadata,
                "objects": [{k: o[k] for k in ("key", "sha256", "byteSize", "mimeType")} for o in objects.values()]}
    version = hashlib.sha256(canonical(portable)).hexdigest()
    return {**portable, "version": version, "objects": list(objects.values()),
            "estimatedBytes": sum(o["byteSize"] for o in objects.values())}


def backup_snapshot(plan):
    if plan.get("backupVersion") != 1:
        raise CatalogError("Unsupported backupVersion")
    snapshot = {k: plan[k] for k in ("backupVersion", "items", "metadata")}
    snapshot["objects"] = [{k: o[k] for k in ("key", "sha256", "byteSize", "mimeType")} for o in plan["objects"]]
    if hashlib.sha256(canonical(snapshot)).hexdigest() != plan["version"]:
        raise CatalogError("Original backup plan changed since preparation")
    return {**snapshot, "version": plan["version"]}


def backup_originals(plan, backup, force_verify=False):
    snapshot = backup_snapshot(plan)
    for obj in plan["objects"]:
        before = identity(obj["path"])
        if before != obj["identity"] or digest_file(obj["path"]) != obj["sha256"] or identity(obj["path"]) != before:
            raise CatalogError("Original changed after planning; re-plan")
        print("private backup", obj["key"], backup.upload(obj, force_verify), flush=True)
    backup.put_json_verified(f"backups/{plan['version']}.json", snapshot)
    return plan["version"]


def restore(backup, version, output, originals=False):
    if not SHA.fullmatch(version):
        raise CatalogError("Restore requires a 64-character catalog version")
    prefix = "backups" if originals else "snapshots"
    response = backup.client.get_object(Bucket=backup.bucket, Key=f"{prefix}/{version}.json")
    with contextlib.closing(response["Body"]) as body:
        payload = body.read(8 * MIB + 1)
    if len(payload) > 8 * MIB:
        raise CatalogError("Recovery descriptor exceeds 8 MiB")
    snapshot = json.loads(payload)
    if originals:
        backup_snapshot(snapshot)
        if snapshot["version"] != version:
            raise CatalogError("Recovery snapshot version mismatch")
        for obj in snapshot["objects"]:
            if not re.fullmatch(r"(originals|metadata)/[a-f0-9]{64}\.[a-z0-9]{1,12}", obj["key"]):
                raise CatalogError("Unsafe original recovery path")
    else:
        validate_plan(snapshot, check_files=False)
        if snapshot["manifest"]["version"] != version:
            raise CatalogError("Recovery snapshot version mismatch")
        derived = [o for o in snapshot["objects"] if o.get("originalBackup") and o["sha256"] != o["originalBackup"]["sha256"]]
        if derived:
            versions = sorted({o["originalBackupVersion"] for o in derived})
            raise CatalogError("Stream encodes are reproducible derivatives, not stored duplicate backups. Restore exact masters with --originals for version(s): " + ", ".join(versions))
    output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    for obj in snapshot["objects"]:
        destination = output / obj["key"]
        if not destination.resolve().is_relative_to(output):
            raise CatalogError("Recovery destination contains a symlink outside the output directory")
        destination.parent.mkdir(parents=True, exist_ok=True)
        if destination.exists():
            if destination.stat().st_size != obj["byteSize"] or digest_file(destination) != obj["sha256"]:
                raise CatalogError("Refusing to replace different existing restored file")
        else:
            temp = destination.with_suffix(destination.suffix + ".partial")
            digest, count = hashlib.sha256(), 0
            response = backup.client.get_object(Bucket=backup.bucket, Key=obj.get("originalBackup", obj)["key"])
            with contextlib.closing(response["Body"]) as body, temp.open("wb") as out:
                for chunk in iter(lambda: body.read(4 * MIB), b""):
                    digest.update(chunk)
                    count += len(chunk)
                    out.write(chunk)
                out.flush()
                os.fsync(out.fileno())
            if count != obj["byteSize"] or digest.hexdigest() != obj["sha256"]:
                temp.unlink(missing_ok=True)
                raise CatalogError("Restored bytes failed SHA256/size validation")
            os.replace(temp, destination)
        obj.update(path=str(destination), identity=identity(destination))
    if not originals:
        atomic_json(output / "catalog.json", snapshot["manifest"])
    atomic_json(output / ("restore-originals-plan.json" if originals else "restore-plan.json"), snapshot)
    return snapshot


def check_public(manifest, allow_local=False):
    validate_manifest(manifest, allow_local)
    for item in manifest["items"]:
        size = item["byteSize"]
        for start, end in ((0, min(31, size - 1)), (max(0, size - 32), size - 1)):
            req = Request(item["url"], headers={"Range": f"bytes={start}-{end}", "Accept-Encoding": "identity", "User-Agent": "CueMediaPublisher/1.0"})
            with urlopen(req, timeout=30, context=tls_context()) as response:
                expected = f"bytes {start}-{end}/{size}"
                if response.status != 206 or response.headers.get("Content-Range") != expected:
                    raise CatalogError("Public origin does not honor byte ranges: " + item["id"])
                if response.headers.get("Content-Encoding", "identity") != "identity":
                    raise CatalogError("Public media must not be transformed/compressed")
                if int(response.headers.get("Content-Length", -1)) != end - start + 1 or len(response.read(33)) != end - start + 1:
                    raise CatalogError("Incorrect public range body/length")
        print("206 range delivery verified:", item["id"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    plan = commands.add_parser("plan", help="Read only explicit selected files; hash, probe and estimate cost. No network.")
    plan.add_argument("selection")
    plan.add_argument("--public-base-url", required=True)
    plan.add_argument("--output", default="build/cue-media/plan.json")
    plan.add_argument("--allow-local-http", action="store_true", help="Loopback-only fixture development")
    check = commands.add_parser("validate", help="Validate a public catalog JSON document")
    check.add_argument("manifest")
    check.add_argument("--allow-local-http", action="store_true")
    backup_plan = commands.add_parser("backup-plan", help="Hash only selected original masters and sanitized metadata; no network")
    backup_plan.add_argument("selection")
    backup_plan.add_argument("--output", default="build/cue-media/originals-plan.json")
    backup_command = commands.add_parser("backup", help="Upload original masters and metadata only to the configured private backup bucket")
    backup_command.add_argument("plan")
    backup_command.add_argument("--config", required=True)
    backup_command.add_argument("--state", default="build/cue-media/state")
    backup_command.add_argument("--force-verify", action="store_true")
    for name in ("publish", "verify"):
        command = commands.add_parser(name, help="Upload/verify both stores then promote catalog" if name == "publish" else "Read back both complete copies and check SHA256")
        command.add_argument("plan")
        command.add_argument("--config", required=True)
        command.add_argument("--state", default="build/cue-media/state")
        if name == "publish":
            command.add_argument("--force-verify", action="store_true")
    recovery = commands.add_parser("restore", help="Recover private snapshot to local disk and verify every file")
    recovery.add_argument("version")
    recovery.add_argument("--output", required=True)
    recovery.add_argument("--config", required=True)
    recovery.add_argument("--state", default="build/cue-media/state")
    recovery.add_argument("--originals", action="store_true", help="Recover a private original-backup version instead of a public catalog version")
    public = commands.add_parser("check-public", help="GET first/last byte ranges through the actual public domain")
    public.add_argument("manifest")
    public.add_argument("--allow-local-http", action="store_true")
    remux = commands.add_parser("faststart", help="Lossless MP4/MOV/M4A layout remux; never overwrites the source")
    remux.add_argument("source")
    remux.add_argument("output")
    args = parser.parse_args()
    try:
        if args.command == "plan":
            result = build_plan(args.selection, args.public_base_url, args.allow_local_http)
            atomic_json(args.output, result)
            atomic_json(Path(args.output).with_name("catalog.json"), result["manifest"])
            print(json.dumps({"plan": str(Path(args.output).resolve()), "items": len(result["manifest"]["items"]),
                              "uniqueObjects": len(result["objects"]), "bytesPerStore": result["estimatedBytesPerStore"],
                              "monthlyStorageUSD": result["estimatedMonthlyUSD"]}, indent=2))
        elif args.command == "validate":
            validate_manifest(read_json(args.manifest), args.allow_local_http)
            print("Catalog valid")
        elif args.command == "backup-plan":
            result = build_backup_plan(args.selection)
            atomic_json(args.output, result)
            print(json.dumps({"plan": str(Path(args.output).resolve()), "version": result["version"],
                "items": len(result["items"]), "metadataSnapshots": len(result["metadata"]),
                "bytes": result["estimatedBytes"], "r2MonthlyStorageBeforeFreeTierUSD": result["estimatedBytes"] / 1e9 * .015}, indent=2))
        elif args.command == "check-public":
            check_public(read_json(args.manifest), args.allow_local_http)
        elif args.command == "faststart":
            source, output = Path(args.source).resolve(strict=True), Path(args.output).resolve()
            if source == output or output.exists():
                raise CatalogError("Choose a new output file; original files are never replaced")
            if source.suffix.lower() not in (".mp4", ".mov", ".m4v", ".m4a") or source.suffix.lower() != output.suffix.lower():
                raise CatalogError("Faststart requires matching MP4/MOV/M4V/M4A source and output extensions")
            subprocess.run(["ffmpeg", "-v", "error", "-n", "-i", str(source), "-map", "0", "-c", "copy", "-movflags", "+faststart", str(output)], check=True)
            if not mp4_faststart(output):
                raise CatalogError("Output does not have a progressive MP4 layout")
            print("Lossless remux ready:", output)
        else:
            config = read_json(args.config)
            with publisher_lock(args.state):
                if args.command in ("restore", "backup"):
                    backup, = stores_from_config(config, args.state, roles=("backup",))
                else:
                    primary, backup = stores_from_config(config, args.state)
                if args.command == "backup":
                    print("Private original backup verified:", backup_originals(read_json(args.plan), backup, args.force_verify))
                elif args.command == "restore":
                    restored = restore(backup, args.version, args.output, args.originals)
                    print("Restored and hash-verified", len(restored["objects"]), "objects; public catalog was not modified")
                else:
                    prepared = read_json(args.plan)
                    validate_plan(prepared, check_files=args.command == "publish")
                    if config["publicBaseURL"].rstrip("/") != prepared["publicBaseURL"]:
                        raise CatalogError("Plan/config public origins differ; make a new plan")
                    if args.command == "publish":
                        print("Published catalog version:", publish(prepared, primary, backup, args.force_verify))
                    else:
                        for obj in prepared["objects"]:
                            backup.verify(obj.get("originalBackup", obj), force=True)
                            if obj.get("deliveryURL"):
                                check_external_identity(obj)
                            else:
                                primary.verify(obj, force=True)
                        print("Both copies verified by full readback")
    except (CatalogError, OSError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Cue media: {error}\n")


if __name__ == "__main__":
    main()
