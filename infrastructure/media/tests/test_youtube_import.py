"""Synthetic imports: no YouTube requests, real media, credentials or cloud writes."""
from http.client import HTTPConnection
import fcntl
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

import catalog
import youtube_import as y
from test_catalog import FakeS3


VIDEO = "abcdefghI_1"
URL = "https://www.youtube.com/watch?v=" + VIDEO


class FakeDownloader:
    calls = []
    info = None

    def __init__(self, options):
        self.options = options
        self.calls.append(options)

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def extract_info(self, url, download):
        assert url == URL and download is False
        return self.info or {"id": VIDEO, "title": "Fixture\nvideo", "duration": 4,
                             "requested_formats": [{"filesize": 20}, {"filesize": 10}]}

    def process_info(self, info):
        path = Path(self.options["outtmpl"].replace("%(ext)s", "mp4"))
        path.write_bytes(b"synthetic original source")
        for hook in self.options["progress_hooks"]:
            hook({"status": "finished", "downloaded_bytes": path.stat().st_size,
                  "total_bytes": path.stat().st_size})


class YouTubeImportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.config = {"stateDirectory": str(self.root / "state"),
                       "downloadDirectory": str(self.root / "downloads"),
                       "connectionFile": str(self.root / "connection.json"),
                       "maxDownloadBytes": 4096, "minFreeBytes": 1024}
        self.queue = y.JobQueue(self.config)
        FakeDownloader.calls, FakeDownloader.info = [], None

    def tearDown(self):
        self.queue.stop()
        self.temp.cleanup()

    def job(self):
        job, _ = self.queue.add(URL)
        return next(j for j in self.queue.jobs if j["id"] == job["id"])

    def download(self, job, config, emit):
        return y.download_video(job, config, emit, FakeDownloader, lambda path, config: 4.0)

    def configure_backup(self):
        path = self.root / "provider.json"
        catalog.atomic_json(path, {"backup": {"endpointURL": "https://backup.invalid", "bucket": "private",
            "accessKeyEnv": "CUE_FIXTURE_ACCESS", "secretKeyEnv": "CUE_FIXTURE_SECRET", "region": "auto"}})
        env = self.root / "credentials.env"
        env.write_text("CUE_FIXTURE_ACCESS=synthetic\nCUE_FIXTURE_SECRET=synthetic\n")
        env.chmod(0o600)
        self.config.update(backupConfig=str(path), backupEnvFile=str(env), backupStateDirectory=str(self.root / "receipts"))

    def test_url_normalization_is_one_canonical_video(self):
        for value in (URL + "&list=ignored", "http://youtube.com/watch?v=" + VIDEO,
                      "https://youtu.be/" + VIDEO + "?si=ignored", "https://m.youtube.com/shorts/" + VIDEO,
                      "https://www.youtube.com/live/" + VIDEO + "/?feature=share",
                      " https://music.youtube.com/watch?v=" + VIDEO + " "):
            self.assertEqual(y.normalize_url(value), (URL, VIDEO))

    def test_rejects_arbitrary_urls_and_ambiguous_ids(self):
        for value in (None, "file:///tmp/video", "https://127.0.0.1/watch?v=" + VIDEO,
                      "https://youtube.com.evil.test/watch?v=" + VIDEO,
                      "https://youtube.com@evil.test/watch?v=" + VIDEO,
                      "https://evil.test@youtube.com/watch?v=" + VIDEO,
                      URL + "&v=aaaaaaaaaaa", "https://youtube.com/playlist?list=PL1",
                      "https://youtu.be/short", URL + "\n--exec evil", "https://youtube.com:443/watch?v=" + VIDEO,
                      "https://youtu.be/" + VIDEO + "/extra", "https://youtube.com/watch?v=" + VIDEO + "%00"):
            with self.subTest(value=value), self.assertRaises(y.ImportErrorSafe):
                y.normalize_url(value)

    def test_duplicate_video_id_does_not_enqueue_twice(self):
        first, created = self.queue.add(URL)
        second, duplicate = self.queue.add("https://youtu.be/" + VIDEO + "?si=ignored")
        self.assertTrue(created)
        self.assertFalse(duplicate)
        self.assertEqual(first["id"], second["id"])
        self.assertEqual(len(self.queue.jobs), 1)

    def test_private_token_and_queue_persist_and_active_job_resumes(self):
        job = self.job()
        self.queue.apply_event(job, {"phase": "backingUp", "_sha256": "a" * 64})
        restored = y.JobQueue(self.config)
        self.assertEqual(restored.token, self.queue.token)
        self.assertEqual(restored.jobs[0]["phase"], "queued")
        self.assertNotIn("_sha256", restored.snapshot()["jobs"][0])
        for name in ("jobs.json", "token.json"):
            self.assertEqual(stat.S_IMODE((self.root / "state" / name).stat().st_mode), 0o600)

    def test_finished_file_is_verified_before_local_ready_then_backed_up(self):
        self.configure_backup()
        job = self.job()
        events = []
        def emit(event):
            events.append(event)
            self.queue.apply_event(job, event)
        def backup(saved, config):
            self.assertEqual(events[-2]["phase"], "downloaded")
            self.assertEqual(events[-1]["phase"], "backingUp")
            self.assertEqual(Path(saved["localPath"]).read_bytes(), b"synthetic original source")
            self.assertEqual(self.queue.snapshot()["jobs"][0]["localPath"], saved["localPath"])
            return "f" * 64
        y.run_job(job, self.config, emit, self.download, backup)
        self.assertEqual(job["phase"], "complete")
        self.assertEqual(job["backupVersion"], "f" * 64)
        self.assertEqual(job["title"], "Fixture video")
        self.assertNotIn(".staging", job["localPath"])
        self.assertEqual(FakeDownloader.calls[0]["format"], y.FORMAT)
        self.assertFalse(FakeDownloader.calls[0]["writeinfojson"])
        self.assertIsNone(FakeDownloader.calls[0]["cookiesfrombrowser"])

    def test_backup_failure_and_retry_reuses_identical_local_file(self):
        self.configure_backup()
        job = self.job()
        emit = lambda event: self.queue.apply_event(job, event)
        def failure(*args):
            raise ConnectionError("secret signed URL https://private.invalid/?token=SECRET")
        y.run_job(job, self.config, emit, self.download, failure)
        self.assertEqual(job["phase"], "failed")
        path = Path(job["localPath"])
        original_identity = catalog.identity(path)
        self.assertNotIn("SECRET", json.dumps(self.queue.snapshot()))
        self.queue.mutate(job["id"], "retry")
        y.run_job(job, self.config, emit, self.download, lambda *args: "e" * 64)
        self.assertEqual(job["phase"], "complete")
        self.assertEqual(len(FakeDownloader.calls), 1)
        self.assertEqual(catalog.identity(path), original_identity)

    def test_known_protected_downloader_error_is_safe_and_stops_before_backup(self):
        self.configure_backup()
        DownloadError = type("DownloadError", (Exception,), {})
        for provider in ("youtube", "soundcloud"):
            with self.subTest(provider=provider):
                job = {**self.job(), "provider": provider}
                events = []
                def protected(*args):
                    raise DownloadError("ERROR: [soundcloud] private-id: This video is DRM protected https://media.invalid/?token=SECRET")
                def unexpected_backup(*args):
                    self.fail("Protected source reached private backup")
                y.run_job(job, self.config, events.append, protected, unexpected_backup)
                self.assertEqual(events, [{"phase": "failed", "error": "This item is protected and cannot be downloaded."}])
                self.assertNotIn("SECRET", json.dumps(events))
                self.assertEqual(list((self.root / "downloads").rglob("*.mp4")), [])
        events = []
        def backup_failure(*args):
            raise DownloadError("This video is DRM protected")
        y.run_job(self.job(), self.config, events.append, self.download, backup_failure)
        self.assertIn("Cue server backup failed", events[-1]["error"])
        self.assertNotIn("cannot be downloaded", events[-1]["error"])

    def test_restart_recovers_finalized_file_before_job_path_was_saved(self):
        job = self.job()
        local = self.download(job, self.config, lambda event: None)
        self.assertNotIn("localPath", job)
        restarted = y.JobQueue(self.config)
        recovered = self.download(restarted.jobs[0], self.config, lambda event: None)
        self.assertEqual(local, recovered)
        self.assertEqual(len(FakeDownloader.calls), 1)

    def test_changed_master_is_never_overwritten_or_uploaded(self):
        job = self.job()
        local = self.download(job, self.config, lambda event: None)
        path = Path(local["localPath"])
        path.write_bytes(b"user modification")
        with self.assertRaisesRegex(y.ImportErrorSafe, "saved video changed"):
            self.download(job, self.config, lambda event: None)
        self.assertEqual(path.read_bytes(), b"user modification")
        self.assertEqual(len(FakeDownloader.calls), 1)

    def test_cancel_keeps_local_file_and_ignores_old_attempt_events(self):
        job = self.job()
        local = self.download(job, self.config, lambda event: None)
        self.queue.apply_event(job, {**local, "phase": "backingUp"})
        self.queue.mutate(job["id"], "cancel")
        self.queue.apply_event(job, {"phase": "complete"}, attempt=0)
        self.assertEqual(job["phase"], "cancelled")
        self.assertTrue(Path(job["localPath"]).is_file())
        self.queue.mutate(job["id"], "retry")
        self.queue.apply_event(job, {"phase": "failed", "error": "old worker"}, attempt=0)
        self.assertEqual(job["phase"], "queued")

    def test_local_only_download_can_be_backed_up_later_without_downloading_again(self):
        job = self.job()
        y.run_job(job, self.config, lambda event: self.queue.apply_event(job, event), self.download)
        self.assertEqual(job["phase"], "savedLocally")
        self.assertTrue(Path(job["localPath"]).is_file())
        self.assertEqual(self.queue.mutate(job["id"], "retry")["phase"], "savedLocally")
        self.configure_backup()
        self.assertEqual(self.queue.mutate(job["id"], "retry")["phase"], "queued")
        y.run_job(job, self.config, lambda event: self.queue.apply_event(job, event), self.download, lambda *_: "e" * 64)
        self.assertEqual(job["phase"], "complete")
        self.assertEqual(len(FakeDownloader.calls), 1)

    def test_missing_configured_store_is_a_backup_failure(self):
        self.config["backupConfig"] = str(self.root / "missing.json")
        job = self.job()
        y.run_job(job, self.config, lambda event: self.queue.apply_event(job, event), self.download)
        self.assertEqual(job["phase"], "failed")
        self.assertIn("Configure Cue server backup", job["error"])

    def test_live_and_playlist_metadata_are_rejected(self):
        for extra in ({"is_live": True}, {"live_status": "is_upcoming"}, {"entries": []}):
            FakeDownloader.info = {"id": VIDEO, "duration": 4, **extra}
            with self.assertRaisesRegex(y.ImportErrorSafe, "finished YouTube video"):
                self.download(self.job(), self.config, lambda event: None)

    def test_free_space_guard_prevents_download(self):
        with patch.object(y.shutil, "disk_usage", return_value=type("Usage", (), {"free": 1})()):
            with self.assertRaisesRegex(y.ImportErrorSafe, "free disk space"):
                self.download(self.job(), self.config, lambda event: None)
        self.assertEqual(FakeDownloader.calls, [])

    def test_verification_failure_never_exposes_local_path(self):
        def failed_probe(*args):
            raise y.ImportErrorSafe("Synthetic verification failed")
        job = self.job()
        with self.assertRaises(y.ImportErrorSafe):
            y.download_video(job, self.config, lambda event: None, FakeDownloader, failed_probe)
        self.assertFalse((self.root / "downloads" / VIDEO / (VIDEO + ".mp4")).exists())
        self.assertTrue((self.root / "downloads" / VIDEO / ".staging" / "source.mp4").exists())

    def test_ffprobe_requires_h264_and_finite_duration(self):
        for payload in ({"streams": [{"codec_type": "video", "codec_name": "vp9"}], "format": {"duration": "4"}},
                        {"streams": [{"codec_type": "video", "codec_name": "h264"}], "format": {"duration": "nan"}}):
            result = subprocess.CompletedProcess([], 0, json.dumps(payload).encode())
            with patch.object(y.subprocess, "run", return_value=result), self.assertRaises(y.ImportErrorSafe):
                y.verify_media(self.root / "source.mp4", self.config)

    def test_private_backup_requires_readback_and_immutable_receipt(self):
        self.configure_backup()
        job = {**self.job(), **self.download(self.job(), self.config, lambda event: None)}
        client = FakeS3()
        calls = []
        def stores(config, state, roles):
            calls.append((state, roles))
            return [catalog.Store(client, "private", "https://backup.invalid", state, workers=1)]
        with patch.dict(os.environ, {}, clear=False):
            version = y.backup_video(job, self.config, stores)
            again = y.backup_video(job, self.config, stores)
        self.assertEqual(version, again)
        self.assertEqual(calls[0][1], ("backup",))
        self.assertEqual(calls[0][0], self.root / "receipts")
        self.assertIn(("private", "backups/" + version + ".json"), client.objects)
        self.assertEqual(len(client.part_calls), 1)
        self.assertTrue(any(self.root.joinpath("receipts").rglob("*.verified.json")))
        receipt = catalog.read_json(self.root / "state" / "backups" / job["id"] / "receipt.json")
        self.assertEqual(receipt["version"], version)
        self.assertNotIn("localPath", client.objects[("private", "backups/" + version + ".json")]["body"].decode())

    def test_corrupt_remote_readback_never_reports_backup_success(self):
        self.configure_backup()
        job = {**self.job(), **self.download(self.job(), self.config, lambda event: None)}
        client = FakeS3()
        client.corrupt_get = True
        def stores(config, state, roles):
            return [catalog.Store(client, "private", "https://backup.invalid", state, workers=1)]
        with patch.dict(os.environ, {}, clear=False), self.assertRaises(catalog.CatalogError):
            y.backup_video(job, self.config, stores)
        self.assertFalse((self.root / "state" / "backups" / job["id"] / "receipt.json").exists())
        self.assertTrue(Path(job["localPath"]).is_file())

    def test_backup_lock_is_nonblocking_and_retains_local_copy(self):
        self.configure_backup()
        job = {**self.job(), **self.download(self.job(), self.config, lambda event: None)}
        with patch.dict(os.environ, {}, clear=False), catalog.publisher_lock(self.root / "receipts"):
            with self.assertRaisesRegex(y.ImportErrorSafe, "backup is busy"):
                y.backup_video(job, self.config)
        self.assertTrue(Path(job["localPath"]).is_file())

    def test_changed_source_before_backup_never_reaches_store(self):
        self.configure_backup()
        job = {**self.job(), **self.download(self.job(), self.config, lambda event: None)}
        Path(job["localPath"]).write_bytes(b"changed after verification")
        def unexpected_store(*args, **kwargs):
            self.fail("Changed video reached cloud storage")
        with patch.dict(os.environ, {}, clear=False), self.assertRaisesRegex(y.ImportErrorSafe, "changed before backup"):
            y.backup_video(job, self.config, unexpected_store)

    def test_worker_lifetime_lock_prevents_duplicate_after_supervisor_restart(self):
        job = self.job()
        workers = y.private_directory(self.root / "state" / "workers")
        events = []
        with open(workers / (job["id"] + ".lock"), "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            y.run_worker(job, self.config, events.append, lambda *args: self.fail("Duplicate worker started"))
        self.assertEqual(events[0]["phase"], "failed")
        self.assertIn("earlier helper", events[0]["error"])
        ran = []
        y.run_worker(job, self.config, events.append, lambda *args: ran.append(True))
        self.assertEqual(ran, [True])

    def test_downloader_worker_does_not_inherit_cloud_credentials(self):
        with patch.dict(os.environ, {"CUE_R2_SECRET_ACCESS_KEY": "secret", "AWS_SECRET_ACCESS_KEY": "secret",
                                    "OPENAI_API_KEY": "secret", "SSL_CERT_FILE": "/fixture/ca.pem"}):
            env = y.worker_environment()
        self.assertNotIn("CUE_R2_SECRET_ACCESS_KEY", env)
        self.assertNotIn("AWS_SECRET_ACCESS_KEY", env)
        self.assertNotIn("OPENAI_API_KEY", env)
        self.assertEqual(env["SSL_CERT_FILE"], "/fixture/ca.pem")

    def test_worker_launch_failure_is_persisted(self):
        job = self.job()
        with patch.object(y.subprocess, "Popen", side_effect=FileNotFoundError()):
            self.queue.start()
            deadline = time.monotonic() + 2
            while job["phase"] != "failed" and time.monotonic() < deadline:
                time.sleep(0.01)
            self.queue.stop()
        self.assertEqual(job["phase"], "failed")
        self.assertIn("could not start", job["error"])


class YouTubeAPITests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        self.queue = y.JobQueue({"stateDirectory": str(root / "state"), "downloadDirectory": str(root / "videos")})
        self.server = y.make_server(self.queue)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join()
        self.temp.cleanup()

    def request(self, method="GET", path="/v1/jobs", body=None, headers=None, authenticated=True):
        connection = HTTPConnection("127.0.0.1", self.server.server_port, timeout=2)
        combined = {"Content-Type": "application/json"}
        if authenticated:
            combined["Authorization"] = "Bearer " + self.queue.token
        combined.update(headers or {})
        connection.request(method, path, body=body, headers=combined)
        response = connection.getresponse()
        status, payload = response.status, json.loads(response.read())
        connection.close()
        return status, payload

    def test_all_routes_require_bearer_auth(self):
        self.assertEqual(self.request(authenticated=False)[0], 401)
        self.assertEqual(self.request("POST", body="{}", authenticated=False)[0], 401)
        self.assertEqual(self.request(headers={"Authorization": "Bearer wrong"})[0], 401)
        self.assertEqual(self.request()[0], 200)

    def test_browser_origin_and_foreign_host_are_rejected_even_with_token(self):
        for headers in ({"Origin": "https://example.com"}, {"Origin": "null"},
                        {"Sec-Fetch-Site": "none"}, {"Referer": "https://example.com"},
                        {"Host": "rebind.example.com"}):
            self.assertEqual(self.request(headers=headers)[0], 403)

    def test_request_size_type_and_arbitrary_url_rejected(self):
        self.assertEqual(self.request("POST", body="x" * (y.MAX_REQUEST + 1))[0], 413)
        self.assertEqual(self.request("POST", body="[]")[0], 400)
        self.assertEqual(self.request("POST", body=json.dumps({"url": "https://evil.invalid"}))[0], 400)
        self.assertEqual(self.request("POST", body="{}", headers={"Content-Type": "text/plain"})[0], 400)
        self.assertEqual(len(self.queue.jobs), 0)

    def test_submit_duplicate_cancel_retry_roundtrip(self):
        status, payload = self.request("POST", body=json.dumps({"url": URL}))
        self.assertEqual(status, 202)
        identifier = payload["job"]["id"]
        self.assertEqual(self.request("POST", body=json.dumps({"url": URL}))[0], 200)
        cancel = self.request("POST", "/v1/jobs/" + identifier + "/cancel", "{}")[1]
        self.assertEqual(cancel["job"]["phase"], "cancelled")
        retry = self.request("POST", "/v1/jobs/" + identifier + "/retry", "{}")[1]
        self.assertEqual(retry["job"]["phase"], "queued")
        listing = self.request()[1]
        self.assertEqual(len(listing["jobs"]), 1)
        self.assertFalse(listing["backupConfigured"])
        self.assertNotIn("token", json.dumps(listing))


if __name__ == "__main__":
    unittest.main()
