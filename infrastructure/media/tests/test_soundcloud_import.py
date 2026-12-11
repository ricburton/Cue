"""SoundCloud import boundaries with synthetic media and private fake storage."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import wave

import catalog
import youtube_import as y
from test_catalog import FakeS3

URL = "https://soundcloud.com/fixture-artist/fixture-track"


class FakeAudioDownloader:
    calls = []
    info = None
    output = b"synthetic encoded audio bytes"

    def __init__(self, options):
        self.options = options
        self.calls.append(options)

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def extract_info(self, url, download, ie_key):
        assert url == URL and download is False and ie_key == "Soundcloud"
        return self.info or {"id": "123456", "title": "Full fixture track", "duration": 180.0,
                             "ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.2", "filesize": 2048,
                             "format_id": "hls_aac_160k", "webpage_url": URL}

    def process_info(self, info):
        destination = Path(self.options["outtmpl"].replace("%(ext)s", info["ext"]))
        destination.write_bytes(self.output)
        for hook in self.options["progress_hooks"]:
            hook({"status": "finished", "downloaded_bytes": len(self.output), "total_bytes": len(self.output)})


class SoundCloudImportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name).resolve()
        self.config = {"stateDirectory": str(self.root / "state"), "downloadDirectory": str(self.root / "videos"),
                       "soundCloudDownloadDirectory": str(self.root / "audio"), "maxDownloadBytes": 10_000_000,
                       "minFreeBytes": 1024}
        self.queue = y.JobQueue(self.config)
        FakeAudioDownloader.calls, FakeAudioDownloader.info = [], None
        FakeAudioDownloader.output = b"synthetic encoded audio bytes"

    def tearDown(self):
        self.queue.stop()
        self.temp.cleanup()

    def job(self):
        public, _ = self.queue.add(URL)
        return next(j for j in self.queue.jobs if j["id"] == public["id"])

    def download(self, job, config, emit):
        return y.download_audio(job, config, emit, FakeAudioDownloader, lambda *args: 180.0)

    def test_canonical_urls_strip_tracking_and_profiles_sets_private_links_fail(self):
        for source in (URL, URL + "/?utm_source=clipboard&in=fixture/set", URL.replace("https://", "http://www.")):
            self.assertEqual(y.resolve_soundcloud_url(source), URL)
        for source in ("https://soundcloud.com/artist", "https://soundcloud.com/artist/sets", "https://soundcloud.com/artist/sets/album",
                       "https://soundcloud.com/artist/likes", "https://soundcloud.com/discover/sets", "https://soundcloud.com/search/sounds",
                       URL + "/s-private", URL + "?secret_token=private", "https://soundcloud.com.evil.test/a/b",
                       "https://evil.test@soundcloud.com/a/b", "https://soundcloud.com:443/a/b", "https://soundcloud.com/a/%2e%2e"):
            with self.subTest(source=source), self.assertRaises(y.ImportErrorSafe):
                y.resolve_soundcloud_url(source)

    def test_short_link_hops_validated_before_requests(self):
        visited = []
        destinations = {"https://on.soundcloud.com/abc": "https://soundcloud.app.goo.gl/def", "https://soundcloud.app.goo.gl/def": URL + "?tracking=x"}
        def redirect(url):
            visited.append(url)
            return destinations[url]
        self.assertEqual(y.resolve_soundcloud_url("https://on.soundcloud.com/abc?si=x", redirect), URL)
        self.assertEqual(len(visited), 2)
        for destination in ("https://evil.test/file", "http://127.0.0.1/file", "//example.com/a", "https://soundcloud.com/artist/sets/album"):
            visited.clear()
            def invalid(url):
                visited.append(url)
                return destination
            with self.assertRaises(y.ImportErrorSafe):
                y.resolve_soundcloud_url("https://on.soundcloud.com/abc", invalid)
            self.assertEqual(visited, ["https://on.soundcloud.com/abc"])

    def test_short_redirect_loops_are_bounded(self):
        visited = []
        def loop(url):
            visited.append(url)
            return url
        with self.assertRaisesRegex(y.ImportErrorSafe, "too many"):
            y.resolve_soundcloud_url("https://on.soundcloud.com/loop", loop)
        self.assertEqual(len(visited), 3)

    def test_provider_identity_and_legacy_jobs_stay_separate(self):
        job = self.job()
        self.assertEqual(job["videoID"], hashlib.sha256(URL.encode()).hexdigest())
        self.assertEqual(job["provider"], "soundcloud")
        self.assertEqual(job["kind"], "audio")
        duplicate, added = self.queue.add(URL + "?tracking=1")
        self.assertFalse(added)
        self.assertEqual(duplicate["id"], job["id"])
        legacy = {"id": "old", "videoID": "abcdefghI_1", "url": "https://www.youtube.com/watch?v=abcdefghI_1",
                  "title": "Legacy", "phase": "complete", "backupVersion": "a" * 64, "createdAt": y.now(), "updatedAt": y.now()}
        self.queue.jobs.append(legacy)
        self.queue.save()
        reloaded = y.JobQueue(self.config)
        public = reloaded.snapshot()["jobs"][1]
        self.assertEqual((public["provider"], public["kind"], public["phase"]), ("youtube", "video", "complete"))
        self.assertEqual(public["backupVersion"], "a" * 64)

    def test_selector_prefers_native_original_without_requiring_codec_metadata(self):
        full = {"format_id": "hls_aac_160k", "ext": "m4a", "vcodec": "none"}
        original = {"format_id": "download", "format_note": "Original", "ext": "flac", "vcodec": "none"}
        self.assertEqual(list(y.soundcloud_format({"formats": [original, full]})), [original])
        unsupported = {**original, "ext": "ogg"}
        self.assertEqual(list(y.soundcloud_format({"formats": [unsupported, full]})), [full])

    def test_selector_rejects_preview_urls_flags_and_restricted_formats(self):
        base = {"format_id": "hls_aac_160k", "ext": "m4a", "vcodec": "none"}
        for mark in ({"format_id": "hls_aac_preview"}, {"preference": -10}, {"url": "https://cdn.invalid/preview/x"},
                     {"url": "https://cdn.invalid/playlist/0/30/x"}, {"snipped": True}, {"has_drm": True}, {"format_note": "Premium"}):
            with self.subTest(mark=mark), self.assertRaises(y.ImportErrorSafe):
                list(y.soundcloud_format({"formats": [{**base, **mark}]}))

    def test_download_audio_finalizes_native_extension_and_source_bytes(self):
        job = self.job()
        local = self.download(job, self.config, lambda event: self.queue.apply_event(job, event))
        self.assertEqual(local["kind"], "audio")
        self.assertEqual(local["trackID"], "123456")
        self.assertEqual(Path(local["localPath"]).suffix, ".m4a")
        self.assertEqual(Path(local["localPath"]).read_bytes(), FakeAudioDownloader.output)
        self.assertEqual(local["_sha256"], hashlib.sha256(FakeAudioDownloader.output).hexdigest())
        self.assertTrue(Path(local["localPath"]).is_relative_to(self.root / "audio"))
        self.assertNotIn(".staging", local["localPath"])
        options = FakeAudioDownloader.calls[0]
        self.assertEqual(options["fixup"], "detect_or_warn")
        self.assertNotIn("postprocessors", options)
        self.assertIsNone(options["cookiesfrombrowser"])
        self.assertFalse(options["writeinfojson"])

    def test_previews_and_playlist_results_are_not_finalized(self):
        base = {"id": "123456", "duration": 180, "ext": "m4a", "vcodec": "none", "webpage_url": URL, "filesize": 2000}
        for extra in ({"entries": []}, {"availability": "premium_only"}, {"format_id": "aac_preview"}, {"webpage_url": "https://example.com/audio"}):
            FakeAudioDownloader.info = {**base, **extra}
            with self.subTest(extra=extra), self.assertRaises(y.ImportErrorSafe):
                self.download(self.job(), self.config, lambda event: None)
            self.assertEqual(list((self.root / "audio").rglob("*.m4a")), [])

    def test_audio_recovery_and_backup_retry_do_not_redownload_or_change_file(self):
        self.config["backupConfig"] = str(self.root / "fixture-provider.json")
        job = self.job()
        events = []
        def emit(event):
            events.append(event)
            self.queue.apply_event(job, event)
        def fail(*args):
            self.assertEqual(events[-2]["phase"], "downloaded")
            raise ConnectionError("sensitive provider detail")
        y.run_job(job, self.config, emit, self.download, fail)
        path = Path(job["localPath"])
        identity = catalog.identity(path)
        self.assertEqual(job["phase"], "failed")
        self.assertIn("Track saved", job["error"])
        self.assertNotIn("sensitive", job["error"])
        self.queue.mutate(job["id"], "retry")
        y.run_job(job, self.config, emit, self.download, lambda *args: "f" * 64)
        self.assertEqual(job["phase"], "complete")
        self.assertEqual(catalog.identity(path), identity)
        self.assertEqual(len(FakeAudioDownloader.calls), 1)

    def test_audio_recovers_after_final_file_link_before_job_update(self):
        job = self.job()
        local = self.download(job, self.config, lambda event: None)
        # Simulate a crash between hard-link and writing final receipt.
        Path(local["localPath"]).with_name(".cue-source.json").unlink()
        recovered = self.download(job, self.config, lambda event: None)
        self.assertEqual(local, recovered)
        self.assertEqual(len(FakeAudioDownloader.calls), 1)

    def test_audio_pending_digest_pins_finalized_copy_across_crash(self):
        job = self.job()
        local = self.download(job, self.config, lambda event: None)
        path = Path(local["localPath"])
        path.with_name(".cue-source.json").unlink()
        path.write_bytes(b"changed during helper restart")
        with self.assertRaisesRegex(y.ImportErrorSafe, "saved track changed"):
            self.download(job, self.config, lambda event: None)
        self.assertEqual(path.read_bytes(), b"changed during helper restart")
        self.assertEqual(len(FakeAudioDownloader.calls), 1)

    def test_probe_accepts_attached_artwork_and_rejects_preview_or_wrong_container(self):
        payload = {"streams": [{"codec_type": "audio", "codec_name": "aac"},
                               {"codec_type": "video", "codec_name": "png", "disposition": {"attached_pic": 1}}],
                   "format": {"duration": "180", "format_name": "mov,mp4,m4a,3gp,3g2,mj2"}}
        def probe():
            return y.verify_audio(self.root / "source.m4a", self.config, 180)
        with patch.object(y.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, json.dumps(payload).encode())):
            self.assertEqual(probe(), 180)
        payload["format"]["duration"] = "30"
        with patch.object(y.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, json.dumps(payload).encode())):
            with self.assertRaisesRegex(y.ImportErrorSafe, "preview or incomplete"):
                probe()
        payload["format"].update(duration="180", format_name="aac")
        with patch.object(y.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, json.dumps(payload).encode())):
            with self.assertRaisesRegex(y.ImportErrorSafe, "playable audio"):
                probe()

    def test_production_probe_reads_real_synthetic_pcm_wave(self):
        ffprobe = shutil.which("ffprobe") or "/opt/homebrew/bin/ffprobe"
        if not Path(ffprobe).is_file():
            self.skipTest("ffprobe is not installed")
        source = self.root / "fixture.wav"
        with wave.open(str(source), "wb") as audio:
            audio.setnchannels(1)
            audio.setsampwidth(2)
            audio.setframerate(8000)
            audio.writeframes(b"\0\0" * 8000 * 4)
        self.assertEqual(y.verify_audio(source, {**self.config, "ffprobePath": ffprobe}, 4), 4)

    def test_private_audio_backup_uses_track_identity_and_exact_immutable_bytes(self):
        job = {**self.job(), **self.download(self.job(), self.config, lambda event: None)}
        config_path, env_path = self.root / "provider.json", self.root / "credentials.env"
        catalog.atomic_json(config_path, {"backup": {"endpointURL": "https://backup.invalid", "bucket": "private",
            "accessKeyEnv": "CUE_FIXTURE_ACCESS", "secretKeyEnv": "CUE_FIXTURE_SECRET", "region": "auto"}})
        env_path.write_text("CUE_FIXTURE_ACCESS=synthetic\nCUE_FIXTURE_SECRET=synthetic\n")
        env_path.chmod(0o600)
        config = {**self.config, "backupConfig": str(config_path), "backupEnvFile": str(env_path)}
        client = FakeS3()
        def stores(config, state, roles):
            self.assertEqual(roles, ("backup",))
            return [catalog.Store(client, "private", "https://backup.invalid", state, workers=1)]
        with patch.dict(os.environ, {}, clear=False):
            version = y.backup_video(job, config, stores)
        snapshot = json.loads(client.objects[("private", "backups/" + version + ".json")]["body"])
        self.assertEqual(snapshot["items"][0]["id"], "soundcloud-123456")
        self.assertEqual(snapshot["items"][0]["kind"], "audio")
        original = snapshot["objects"][0]
        self.assertEqual(original["sha256"], job["_sha256"])
        self.assertEqual(client.objects[("private", original["key"])]["body"], FakeAudioDownloader.output)
        Path(job["localPath"]).write_bytes(b"changed source")
        with patch.dict(os.environ, {}, clear=False), self.assertRaisesRegex(y.ImportErrorSafe, "changed before backup"):
            y.backup_video(job, config, stores)


if __name__ == "__main__":
    unittest.main()
