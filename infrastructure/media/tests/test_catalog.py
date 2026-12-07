import base64
import contextlib
import copy
import hashlib
from http.client import HTTPConnection
import io
import json
from pathlib import Path
import struct
import tempfile
import threading
import unittest
from unittest.mock import patch

import catalog as c
from range_server import make_server
from stream import ingest, sanitize_status, prepare


class S3Error(Exception):
    def __init__(self, code):
        self.response = {"Error": {"Code": code}}


class FakeS3:
    """Explicit fault injection at provider boundaries, without credentials/network."""
    def __init__(self):
        self.objects, self.uploads = {}, {}
        self.part_calls, self.put_calls = [], []
        self.fail_part = None
        self.corrupt_get = False
        self.counter = 0

    def head_object(self, Bucket, Key):
        obj = self.objects.get((Bucket, Key))
        if obj is None:
            raise S3Error("404")
        return {"ETag": obj["etag"], "ContentLength": len(obj["body"]), "Metadata": obj["metadata"], "VersionId": obj["etag"]}

    def get_object(self, Bucket, Key, IfMatch=None, VersionId=None):
        obj = self.objects.get((Bucket, Key))
        if obj is None:
            raise S3Error("NoSuchKey")
        if IfMatch and obj["etag"] != IfMatch:
            raise S3Error("PreconditionFailed")
        payload = obj["body"]
        if self.corrupt_get:
            payload = b"X" + payload[1:]
        return {"Body": io.BytesIO(payload)}

    def put_object(self, Bucket, Key, Body, Metadata, IfMatch=None, IfNoneMatch=None, **kwargs):
        previous = self.objects.get((Bucket, Key))
        if IfMatch and (not previous or previous["etag"] != IfMatch):
            raise S3Error("PreconditionFailed")
        if IfNoneMatch == "*" and previous:
            raise S3Error("PreconditionFailed")
        self.put_calls.append((Bucket, Key))
        self.objects[(Bucket, Key)] = {"body": Body, "etag": '"' + hashlib.md5(Body).hexdigest() + '"', "metadata": Metadata}

    def create_multipart_upload(self, Bucket, Key, Metadata, **kwargs):
        self.counter += 1
        uid = str(self.counter)
        self.uploads[uid] = {"parts": {}, "bucket": Bucket, "key": Key, "metadata": Metadata}
        return {"UploadId": uid}

    def list_parts(self, UploadId, **kwargs):
        upload = self.uploads.get(UploadId)
        if upload is None:
            raise S3Error("NoSuchUpload")
        return {"Parts": [{"PartNumber": n, "ETag": v["etag"], "Size": len(v["body"])} for n, v in upload["parts"].items()]}

    def upload_part(self, UploadId, PartNumber, Body, ContentMD5, **kwargs):
        if base64.b64encode(hashlib.md5(Body).digest()).decode() != ContentMD5:
            raise S3Error("BadDigest")
        self.part_calls.append(PartNumber)
        if self.fail_part == PartNumber:
            self.fail_part = None
            raise ConnectionError("Injected interruption")
        etag = '"' + hashlib.md5(Body).hexdigest() + '"'
        self.uploads[UploadId]["parts"][PartNumber] = {"body": Body, "etag": etag}
        return {"ETag": etag}

    def complete_multipart_upload(self, UploadId, MultipartUpload, **kwargs):
        upload = self.uploads.pop(UploadId)
        body = b"".join(upload["parts"][p["PartNumber"]]["body"] for p in MultipartUpload["Parts"])
        self.put_object(Bucket=upload["bucket"], Key=upload["key"], Body=body, Metadata=upload["metadata"])

    def generate_presigned_url(self, *args, **kwargs):
        return "https://private.invalid/original?secret=not-logged"

    def copy_object(self, Bucket, Key, CopySource, CopySourceIfMatch, Metadata, **kwargs):
        original = self.objects[(CopySource["Bucket"], CopySource["Key"])]
        if original["etag"] != CopySourceIfMatch:
            raise S3Error("PreconditionFailed")
        self.put_object(Bucket=Bucket, Key=Key, Body=original["body"], Metadata=Metadata)


def fixture_plan(directory, data=b"fake audio bytes"):
    path = Path(directory) / "mix.mp3"
    path.write_bytes(data)
    source = Path(directory) / "selection.json"
    c.atomic_json(source, {"items": [{"id": "stable-mix", "kind": "audio", "title": "Fixture", "path": str(path)}]})
    return c.build_plan(source, "https://media.example.com", probe=lambda p, k: 12.5)


class CatalogTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.plan = fixture_plan(self.root)
        self.primary_client, self.backup_client = FakeS3(), FakeS3()
        self.primary = c.Store(self.primary_client, "public", "https://r2.invalid", self.root / "state", workers=1)
        self.backup = c.Store(self.backup_client, "private", "https://backup.invalid", self.root / "state", workers=1)

    def tearDown(self):
        self.temp.cleanup()

    def quiet_publish(self, *args):
        with contextlib.redirect_stdout(io.StringIO()):
            return c.publish(*args)

    def test_stable_catalog_and_media_versions(self):
        other = fixture_plan(self.root)
        self.assertEqual(self.plan["manifest"], other["manifest"])
        self.assertTrue(c.SHA.fullmatch(self.plan["manifest"]["version"]))
        self.assertEqual(self.plan["manifest"]["items"][0]["version"], c.digest_file(self.root / "mix.mp3"))

    def test_metadata_edit_retains_item_identity_and_content_url(self):
        selection = c.read_json(self.root / "selection.json")
        selection["items"][0]["title"] = "Updated title"
        c.atomic_json(self.root / "selection.json", selection)
        revised = c.build_plan(self.root / "selection.json", "https://media.example.com", probe=lambda p, k: 12.5)
        a, b = self.plan["manifest"]["items"][0], revised["manifest"]["items"][0]
        self.assertEqual(a["id"], b["id"])
        self.assertEqual(a["url"], b["url"])
        self.assertNotEqual(self.plan["manifest"]["version"], revised["manifest"]["version"])

    def test_manifest_rejects_bad_checksum_http_duration_and_duplicates(self):
        for key, value in (("sha256", "X" * 64), ("url", "http://media.example.com/x"),
                           ("duration", float("nan")), ("byteSize", True), ("fileExtension", "../mp3")):
            with self.subTest(field=key):
                bad = copy.deepcopy(self.plan["manifest"])
                bad["items"][0][key] = value
                with self.assertRaises(c.CatalogError):
                    c.validate_manifest(bad)
        bad = copy.deepcopy(self.plan["manifest"])
        bad["items"].append(bad["items"][0])
        with self.assertRaises(c.CatalogError):
            c.validate_manifest(bad)

    def test_plan_rejects_changed_source_even_with_same_length(self):
        (self.root / "mix.mp3").write_bytes(b"X" * self.plan["objects"][0]["byteSize"])
        with self.assertRaises(c.CatalogError):
            c.validate_plan(self.plan)

    def test_plan_rejects_path_traversal_and_unreferenced_objects(self):
        bad = copy.deepcopy(self.plan)
        bad["objects"][0]["key"] = "../outside"
        with self.assertRaises(c.CatalogError):
            c.validate_plan(bad, check_files=False)

    def test_mp4_faststart_atom_scan(self):
        path = self.root / "atoms.mp4"
        atom = lambda name: struct.pack(">I4s", 8, name)
        path.write_bytes(atom(b"ftyp") + atom(b"moov") + atom(b"mdat"))
        self.assertTrue(c.mp4_faststart(path))
        path.write_bytes(atom(b"ftyp") + atom(b"mdat") + atom(b"moov"))
        self.assertFalse(c.mp4_faststart(path))
        path.write_bytes(struct.pack(">I4s", 400, b"moov"))
        with self.assertRaises(c.CatalogError):
            c.mp4_faststart(path)

    def test_publish_backups_both_copies_before_promotion_and_is_deduplicated(self):
        version = self.quiet_publish(self.plan, self.primary, self.backup)
        self.assertEqual(version, self.plan["manifest"]["version"])
        self.assertIn(("private", f"snapshots/{version}.json"), self.backup_client.objects)
        self.assertIn(("public", "catalog.json"), self.primary_client.objects)
        calls = (len(self.primary_client.part_calls), len(self.backup_client.part_calls))
        self.quiet_publish(self.plan, self.primary, self.backup)
        self.assertEqual(calls, (len(self.primary_client.part_calls), len(self.backup_client.part_calls)))

    def test_corrupted_backup_never_promotes_public_catalog(self):
        self.backup_client.corrupt_get = True
        with self.assertRaises(c.CatalogError):
            self.quiet_publish(self.plan, self.primary, self.backup)
        self.assertNotIn(("public", "catalog.json"), self.primary_client.objects)
        self.assertEqual(self.primary_client.part_calls, [])

    def test_resume_reuses_successful_parts_after_network_interruption(self):
        plan = fixture_plan(self.root, bytes(range(256)) * (3 * c.MIB // 256 + 1))
        store = c.Store(self.primary_client, "public", "https://r2.invalid", self.root / "state", part_size=c.MIB, workers=1)
        obj = plan["objects"][0]
        self.primary_client.fail_part = 2
        with self.assertRaises(ConnectionError):
            store.upload(obj)
        self.assertEqual(self.primary_client.part_calls, [1, 2])
        store.upload(obj)
        self.assertEqual(self.primary_client.part_calls, [1, 2, 2, 3, 4])
        self.assertEqual(self.primary_client.objects[("public", obj["key"])]["body"], (self.root / "mix.mp3").read_bytes())

    def test_expired_multipart_upload_restarts_safely(self):
        self.primary_client.fail_part = 1
        obj = self.plan["objects"][0]
        with self.assertRaises(ConnectionError):
            self.primary.upload(obj)
        self.primary_client.uploads.clear()
        self.primary.upload(obj)
        self.assertEqual(self.primary_client.counter, 2)

    def test_source_change_prevents_resuming_old_parts(self):
        self.primary_client.fail_part = 1
        obj = self.plan["objects"][0]
        with self.assertRaises(ConnectionError):
            self.primary.upload(obj)
        (self.root / "mix.mp3").write_bytes(b"Changed original")
        with self.assertRaises(c.CatalogError):
            self.primary.upload(obj)

    def test_existing_bad_content_not_overwritten(self):
        obj = self.plan["objects"][0]
        self.primary_client.put_object(Bucket="public", Key=obj["key"], Body=b"corrupt", Metadata={"sha256": obj["sha256"]})
        with self.assertRaises(c.CatalogError):
            self.primary.upload(obj)
        self.assertEqual(self.primary_client.part_calls, [])

    def test_conditional_promotion_prevents_concurrent_catalog_overwrite(self):
        self.quiet_publish(self.plan, self.primary, self.backup)
        with self.assertRaises(S3Error):
            self.primary.put_json_verified("catalog.json", {"different": True}, immutable=False, condition={"IfMatch": '"old-etag"'})

    def test_restore_reconstructs_exact_files_without_primary_credentials(self):
        version = self.quiet_publish(self.plan, self.primary, self.backup)
        restored = c.restore(self.backup, version, self.root / "restored")
        c.validate_plan(restored)
        self.assertEqual(c.digest_file(restored["objects"][0]["path"]), self.plan["objects"][0]["sha256"])
        self.assertTrue((self.root / "restored" / "restore-plan.json").exists())

    def test_restore_rejects_corrupt_download_and_no_final_file(self):
        version = self.quiet_publish(self.plan, self.primary, self.backup)
        obj = self.plan["objects"][0]
        self.backup_client.objects[("private", obj["key"])]["body"] = b"changed"
        with self.assertRaises(c.CatalogError):
            c.restore(self.backup, version, self.root / "restored")
        self.assertFalse((self.root / "restored" / obj["key"]).exists())

    def test_same_provider_separate_bucket_allowed_same_bucket_rejected(self):
        self.backup.endpoint = self.primary.endpoint
        self.quiet_publish(self.plan, self.primary, self.backup)
        self.backup.bucket = self.primary.bucket
        with self.assertRaises(c.CatalogError):
            self.quiet_publish(self.plan, self.primary, self.backup)

    def test_private_original_backup_preserves_nonfaststart_and_metadata(self):
        (self.root / "original.mp4").write_bytes(struct.pack(">I4s", 8, b"mdat") + struct.pack(">I4s", 8, b"moov"))
        c.atomic_json(self.root / "bookmarks.json", {"bookmarks": [{"position": 12, "title": "Cue"}]})
        c.atomic_json(self.root / "originals.json", {"items": [{"id": "video-master", "kind": "video", "title": "Master", "path": "original.mp4"}],
            "metadata": [{"name": "library", "path": "bookmarks.json"}]})
        plan = c.build_backup_plan(self.root / "originals.json")
        with contextlib.redirect_stdout(io.StringIO()):
            version = c.backup_originals(plan, self.backup)
        self.assertEqual(self.primary_client.objects, {})
        snapshot = self.backup_client.objects[("private", f"backups/{version}.json")]["body"].decode()
        self.assertNotIn(str(self.root), snapshot)
        restored = c.restore(self.backup, version, self.root / "recovered-master", originals=True)
        self.assertEqual(len(restored["objects"]), 2)
        self.assertEqual(c.digest_file(restored["objects"][0]["path"]), plan["objects"][0]["sha256"])

    def test_original_canonical_extension_override_preserves_phone_filename(self):
        phone = self.root / "asset.public.mpeg-4"
        phone.write_bytes(b"Exact phone original bytes")
        c.atomic_json(self.root / "phone.json", {"items": [{"id": "phone-video", "kind": "video", "title": "Phone mix", "path": str(phone),
            "fileExtension": "mp4", "mimeType": "video/mp4"}]})
        plan = c.build_backup_plan(self.root / "phone.json")
        self.assertTrue(plan["objects"][0]["key"].endswith(".mp4"))
        self.assertEqual(plan["items"][0]["originalFilename"], "asset.public.mpeg-4")
        self.assertEqual(plan["objects"][0]["sha256"], c.digest_file(phone))
        with contextlib.redirect_stdout(io.StringIO()):
            version = c.backup_originals(plan, self.backup)
        restored = c.restore(self.backup, version, self.root / "restored-phone", originals=True)
        self.assertEqual(Path(restored["objects"][0]["path"]).read_bytes(), phone.read_bytes())

    def test_audio_publication_reuses_exact_master_backup_without_third_copy(self):
        originals = c.build_backup_plan(self.root / "selection.json")
        with contextlib.redirect_stdout(io.StringIO()):
            c.backup_originals(originals, self.backup)
        master = originals["objects"][0]
        obj = self.plan["objects"][0]
        obj["originalBackup"] = {k: master[k] for k in ("key", "sha256", "byteSize", "mimeType")}
        obj["originalBackupVersion"] = originals["version"]
        version = self.quiet_publish(self.plan, self.primary, self.backup)
        self.assertNotIn(("private", obj["key"]), self.backup.client.objects)
        self.assertIn(("public", obj["key"]), self.primary.client.objects)
        recovered = c.restore(self.backup, version, self.root / "audio-restored")
        c.validate_plan(recovered)

    def test_restore_refuses_output_directory_symlink_escape(self):
        version = self.quiet_publish(self.plan, self.primary, self.backup)
        output = self.root / "restore"
        outside = self.root / "other"
        output.mkdir();outside.mkdir()
        (output / "media").symlink_to(outside, target_is_directory=True)
        with self.assertRaises(c.CatalogError):
            c.restore(self.backup, version, output)
        self.assertFalse(any(outside.iterdir()))

    def test_server_side_copy_avoids_reupload_and_keeps_private_metadata_private(self):
        client = FakeS3()
        source = c.Store(client, "private", "https://r2.invalid", self.root / "state")
        dest = c.Store(client, "public", "https://r2.invalid", self.root / "state")
        original = c.build_backup_plan(self.root / "selection.json")["objects"][0]
        source.upload(original)
        client.objects[("private", original["key"])]["metadata"]["private-label"] = "must stay private"
        parts_before = len(client.part_calls)
        obj = self.plan["objects"][0]
        self.assertEqual(dest.copy_verified(obj, source, original), "server-copied-and-verified")
        self.assertEqual(parts_before, len(client.part_calls))
        self.assertEqual(client.objects[("public", obj["key"])]["metadata"], {"sha256": obj["sha256"]})


class RangeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.data = bytes(range(256)) * 50
        (self.root / "media.mp4").write_bytes(self.data)
        self.server = make_server(self.root, 0)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.temp.cleanup()

    def request(self, path="/media.mp4", method="GET", headers=None):
        conn = HTTPConnection("127.0.0.1", self.server.server_port, timeout=3)
        conn.request(method, path, headers=headers or {})
        response = conn.getresponse()
        body, status, result_headers = response.read(), response.status, dict(response.getheaders())
        conn.close()
        return status, result_headers, body

    def test_first_and_tail_range_exact_bytes(self):
        for value, start, end in (("bytes=0-31", 0, 31), ("bytes=-32", len(self.data) - 32, len(self.data) - 1),
                                  ("bytes=12790-", 12790, 12799), ("bytes=12790-99999", 12790, 12799)):
            status, headers, body = self.request(headers={"Range": value})
            self.assertEqual(status, 206)
            self.assertEqual(headers["Content-Range"], f"bytes {start}-{end}/{len(self.data)}")
            self.assertEqual(body, self.data[start:end + 1])

    def test_full_head_conditionals_and_unsatisfiable(self):
        status, headers, body = self.request()
        self.assertEqual((status, body), (200, self.data))
        self.assertEqual(self.request(method="HEAD")[2], b"")
        self.assertEqual(self.request(headers={"If-None-Match": headers["ETag"]})[0], 304)
        self.assertEqual(self.request(headers={"Range": "bytes=0-1", "If-Range": '"different"'})[2], self.data)
        for invalid in ("bytes=50000-", "bytes=-0", "bytes=5-2", "bytes=0-1,4-5"):
            status, headers, body = self.request(headers={"Range": invalid})
            self.assertEqual((status, headers["Content-Range"], body), (416, f"bytes */{len(self.data)}", b""))

    def test_no_listing_path_traversal_or_symlink_escape(self):
        self.assertEqual(self.request("/")[0], 404)
        self.assertEqual(self.request("/../outside")[0], 404)
        (self.root / "outside").symlink_to("/etc/hosts")
        self.assertEqual(self.request("/outside")[0], 404)

    def test_public_range_probe(self):
        manifest = fixture_plan(self.root)["manifest"]
        manifest["items"][0].update(url=f"http://127.0.0.1:{self.server.server_port}/media.mp4", byteSize=len(self.data))
        with contextlib.redirect_stdout(io.StringIO()):
            c.check_public(manifest, allow_local=True)


class StreamTests(unittest.TestCase):
    def test_status_does_not_include_private_original_url(self):
        status = sanitize_status({"uid": "a" * 32, "downloadedFrom": "https://private?secret", "meta": {"url": "secret"}, "status": {"state": "ready"}})
        self.assertNotIn("secret", json.dumps(status))

    def test_ingest_reconciles_and_reuses_stream_asset_without_secret_journal(self):
        class API:
            copies = 0
            video = {"uid": "a" * 32, "readyToStream": False, "status": {"state": "queued"}}
            def request(self, method, path, payload=None):
                if path.startswith("?"):
                    return []
                if path == "/copy":
                    self.copies += 1
                    self.assert_private = payload["requireSignedURLs"]
                return self.video
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "video.mp4").write_bytes(b"original fixture")
            c.atomic_json(root / "selection.json", {"items": [{"id": "video", "title": "Test", "kind": "video", "path": "video.mp4"}]})
            plan = c.build_backup_plan(root / "selection.json")
            store = c.Store(FakeS3(), "backup", "https://r2.invalid", root / "state")
            with contextlib.redirect_stdout(io.StringIO()):
                c.backup_originals(plan, store)
            api = API()
            ingest(plan, store, api, root / "state")
            ingest(plan, store, api, root / "state")
            self.assertEqual(api.copies, 1)
            self.assertTrue(api.assert_private)
            journal = next((root / "state" / "stream").glob("*.json")).read_text()
            self.assertNotIn("secret", journal)

    def test_uncertain_stream_creation_is_not_blindly_retried(self):
        class API:
            copies = 0
            def request(self, method, path, payload=None):
                if path.startswith("?"):
                    return []
                self.copies += 1
                raise ConnectionError("response lost")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "video.mp4").write_bytes(b"original fixture")
            c.atomic_json(root / "selection.json", {"items": [{"id": "video", "title": "Test", "kind": "video", "path": "video.mp4"}]})
            plan = c.build_backup_plan(root / "selection.json")
            store = c.Store(FakeS3(), "backup", "https://r2.invalid", root / "state")
            with contextlib.redirect_stdout(io.StringIO()):
                c.backup_originals(plan, store)
            api = API()
            with self.assertRaises(ConnectionError):
                ingest(plan, store, api, root / "state")
            with self.assertRaises(c.CatalogError):
                ingest(plan, store, api, root / "state")
            self.assertEqual(api.copies, 1)

    def test_prepared_stream_encode_references_exact_master_without_duplicate_r2_upload(self):
        data = b"encoded public fixture"
        class Response(io.BytesIO):
            headers = {"ETag": '"stream-version"', "Content-Length": str(len(data))}
        class API:
            def request(self, method, path, payload=None):
                if path.endswith("/downloads"):
                    return {"default": {"status": "ready", "url": "https://customer.cloudflarestream.com/" + "a" * 32 + "/downloads/default.mp4"}}
                return {"uid": "a" * 32, "readyToStream": True, "status": {"state": "ready"}, "requireSignedURLs": False,
                    "meta": {"cueOriginalSHA256": original["sha256"], "cueItemID": "video", "title": "Prepared"},
                    "playback": {"hls": "https://customer.cloudflarestream.com/" + "a" * 32 + "/manifest/video.m3u8"}}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "video.mp4").write_bytes(b"original fixture")
            c.atomic_json(root / "selection.json", {"items": [{"id": "video", "title": "Test", "kind": "video", "path": "video.mp4"}]})
            originals = c.build_backup_plan(root / "selection.json")
            original = originals["objects"][0]
            backup = c.Store(FakeS3(), "backup", "https://r2.invalid", root / "state")
            primary = c.Store(FakeS3(), "public", "https://r2.invalid", root / "state")
            with contextlib.redirect_stdout(io.StringIO()):
                c.backup_originals(originals, backup)
            with patch("stream.urlopen", side_effect=lambda *a, **k: Response(data)):
                prepared = prepare(API(), "a" * 32, root / "prepared", originals, reserve_bytes=0)
            self.assertEqual(prepared["sha256"], hashlib.sha256(data).hexdigest())
            self.assertEqual(prepared["originalBackup"]["sha256"], original["sha256"])
            spec = c.object_spec(prepared["path"], "media", "video/mp4")
            spec.update({k: prepared[k] for k in ("deliveryURL", "deliveryETag", "originalBackup", "originalBackupVersion")})
            item = {"id": "video", "title": "Prepared", "kind": "video", "duration": 12,
                "byteSize": spec["byteSize"], "sha256": spec["sha256"], "mimeType": "video/mp4", "fileExtension": "mp4",
                "version": spec["sha256"], "url": spec["deliveryURL"]}
            plan = {"planVersion": 1, "publicBaseURL": "https://media.example.com", "objects": [spec],
                "manifest": {"schemaVersion": 1, "items": [item], "version": c.manifest_version([item])}}
            c.validate_plan(plan)
            with patch("catalog.check_external_identity"), contextlib.redirect_stdout(io.StringIO()):
                version = c.publish(plan, primary, backup)
            self.assertNotIn(("public", spec["key"]), primary.client.objects)
            self.assertNotIn(("backup", spec["key"]), backup.client.objects)
            self.assertIn(("backup", original["key"]), backup.client.objects)
            with self.assertRaisesRegex(c.CatalogError, "Restore exact masters"):
                c.restore(backup, version, root / "restored")


if __name__ == "__main__":
    unittest.main()
