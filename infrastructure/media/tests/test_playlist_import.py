"""Bounded metadata expansion and persistent playlist membership; no live calls."""
import copy
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import catalog
import youtube_import as y
from test_youtube_import import FakeDownloader, URL as VIDEO_URL

PLAYLIST = "https://www.youtube.com/playlist?list=PLabcdefghijk123456"
SECOND = "https://www.youtube.com/playlist?list=PLanotherlist123456"
SOUNDCLOUD = "https://soundcloud.com/fixture-artist/sets/fixture-playlist"


def video(identifier="abcdefghI_1"):
    return {"url": "https://www.youtube.com/watch?v=" + identifier, "id": identifier, "ie_key": "Youtube", "title": identifier}


def audio(slug="first", identifier="123"):
    return {"url": "https://soundcloud.com/artist/" + slug, "id": identifier, "ie_key": "Soundcloud", "title": slug}


class FakePlaylistDownloader:
    options = None
    calls = []
    info = None
    resolved = None

    def __init__(self, options):
        type(self).options = options

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def extract_info(self, url, download, process, ie_key):
        self.calls.append((url, download, process, ie_key))
        assert download is False and process is False
        if ie_key == "Soundcloud":
            return self.resolved
        return self.info


class PlaylistImportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name).resolve()
        self.config = {"stateDirectory": str(self.root / "state"), "downloadDirectory": str(self.root / "videos"),
                       "soundCloudDownloadDirectory": str(self.root / "audio"), "maxDownloadBytes": 4096, "minFreeBytes": 1024}
        self.queue = y.JobQueue(self.config)
        FakePlaylistDownloader.calls, FakePlaylistDownloader.info, FakePlaylistDownloader.resolved = [], None, None

    def tearDown(self):
        self.queue.stop()
        self.temp.cleanup()

    def add(self, url=PLAYLIST):
        public, _ = self.queue.add(url)
        return next(j for j in self.queue.jobs if j["id"] == public["id"])

    def expand(self, parent, entries, title="Playlist"):
        self.queue.apply_event(parent, {"_playlistEntries": entries, "title": title})
        return [next(j for j in self.queue.jobs if j["id"] == i) for i in parent.get("childIDs", [])]

    def test_playlist_urls_are_explicit_and_single_normalizers_remain_single(self):
        for url in (PLAYLIST, "https://youtube.com/watch?v=abcdefghI_1&list=PLabcdefghijk123456&index=4",
                    "https://youtu.be/abcdefghI_1?list=PLabcdefghijk123456"):
            self.assertEqual(y.normalize_import_url(url), (PLAYLIST, "PLabcdefghijk123456", "youtube", "playlist"))
        self.assertEqual(y.normalize_import_url(SOUNDCLOUD + "?si=x")[2:], ("soundcloud", "playlist"))
        self.assertEqual(y.normalize_url(VIDEO_URL + "&list=PLabcdefghijk123456")[0], VIDEO_URL)
        for invalid in ("https://youtube.com/@channel?list=PLabcdefghijk123456", PLAYLIST + "&list=PLsecondlist12345",
                        "https://youtube.com/playlist?list=short", SOUNDCLOUD + "/s-private", "https://soundcloud.com/artist/sets"):
            with self.subTest(invalid=invalid), self.assertRaises(y.ImportErrorSafe):
                y.normalize_import_url(invalid)

    def test_soundcloud_shortlinks_allow_sets_only_when_explicitly_enabled(self):
        url = y.resolve_soundcloud_url("https://on.soundcloud.com/abc", lambda _: SOUNDCLOUD, allow_playlist=True)
        self.assertEqual(url, SOUNDCLOUD)
        with self.assertRaises(y.ImportErrorSafe):
            y.resolve_soundcloud_url("https://on.soundcloud.com/abc", lambda _: SOUNDCLOUD)

    def test_flat_extraction_is_fixed_provider_bounded_and_sanitized(self):
        parent = self.add()
        FakePlaylistDownloader.info = {"_type": "playlist", "id": parent["videoID"], "title": "List", "entries": [video(), None, video("abcdefghI_2")]}
        events = []
        y.expand_playlist(parent, self.config, events.append, FakePlaylistDownloader)
        self.assertEqual(FakePlaylistDownloader.calls, [(PLAYLIST, False, False, "YoutubeTab")])
        self.assertTrue(FakePlaylistDownloader.options["extract_flat"])
        self.assertTrue(FakePlaylistDownloader.options["skip_download"])
        self.assertEqual(FakePlaylistDownloader.options["playlistend"], 501)
        self.assertEqual(len(events), 1)
        self.assertIsNone(events[0]["_playlistEntries"][1])
        self.assertEqual(events[0]["_playlistEntries"][0]["url"], VIDEO_URL)
        self.assertNotIn("formats", events[0])

    def test_soundcloud_numeric_stubs_resolve_only_exact_trusted_api_form(self):
        parent = self.add(SOUNDCLOUD)
        FakePlaylistDownloader.info = {"_type": "playlist", "entries": [audio(),
            {"url": "https://api-v2.soundcloud.com/tracks/456", "id": "456", "ie_key": "Soundcloud", "_type": "url_transparent"},
            {"url": "https://api-v2.soundcloud.com/tracks/999?secret_token=x", "ie_key": "Soundcloud"},
            {"url": "https://example.com/tracks/999", "ie_key": "Soundcloud"}]}
        FakePlaylistDownloader.resolved = {"id": "456", "title": "Resolved", "webpage_url": "https://soundcloud.com/artist/resolved"}
        events = []
        y.expand_playlist(parent, self.config, events.append, FakePlaylistDownloader)
        self.assertEqual(len(FakePlaylistDownloader.calls), 2)
        entries = events[0]["_playlistEntries"]
        self.assertEqual(entries[1]["trackID"], "456")
        self.assertEqual(entries[1]["url"], "https://soundcloud.com/artist/resolved")
        self.assertIsNone(entries[2])
        self.assertIsNone(entries[3])

    def test_untrusted_entries_cannot_recurse_change_provider_or_run_shell(self):
        parent = self.add()
        hostile = [{"url": "file:///etc/passwd"}, {"url": "https://127.0.0.1/admin"}, {"url": SOUNDCLOUD},
                   {"url": VIDEO_URL, "ie_key": "Generic"}, {"url": PLAYLIST, "_type": "playlist"},
                   {"url": VIDEO_URL, "id": "differentid"}, {"url": "$(touch /tmp/wrong)"}]
        children = self.expand(parent, [video(), *hostile])
        self.assertEqual(len(children), 1)
        self.assertEqual(parent["unavailableCount"], len(hostile))
        self.queue.apply_event(children[0], {"phase": "complete", "backupVersion": "a" * 64})
        self.assertEqual(parent["phase"], "partial")

    def test_cap_consumes_501_at_most_and_commits_no_partial_playlist(self):
        parent = self.add()
        visited = []
        def entries():
            for i in range(1000):
                visited.append(i)
                yield video()
        FakePlaylistDownloader.info = {"_type": "playlist", "entries": entries()}
        events = []
        with self.assertRaisesRegex(y.ImportErrorSafe, "exceeds 500"):
            y.expand_playlist(parent, self.config, events.append, FakePlaylistDownloader)
        self.assertEqual(len(visited), 501)
        self.assertEqual(events, [])
        self.assertEqual(len(self.queue.jobs), 1)

    def test_pagination_failure_does_not_emit_completed_prefix(self):
        parent = self.add()
        def interrupted():
            yield video()
            raise ConnectionError("pagination failed")
        FakePlaylistDownloader.info = {"_type": "playlist", "entries": interrupted()}
        events = []
        with self.assertRaises(ConnectionError):
            y.expand_playlist(parent, self.config, events.append, FakePlaylistDownloader)
        self.assertEqual(events, [])

    def test_declared_missing_items_remain_unavailable_not_complete(self):
        parent = self.add()
        FakePlaylistDownloader.info = {"_type": "playlist", "playlist_count": 3, "entries": [video()]}
        events = []
        y.expand_playlist(parent, self.config, events.append, FakePlaylistDownloader)
        self.queue.apply_event(parent, events[0])
        child = next(j for j in self.queue.jobs if j.get("kind") == "video")
        self.queue.apply_event(child, {"phase": "complete"})
        self.assertEqual((parent["totalCount"], parent["completedCount"], parent["unavailableCount"]), (3, 1, 2))
        self.assertEqual(parent["phase"], "partial")

    def test_atomic_expansion_and_restart_keep_order_repeats_and_one_worker(self):
        parent = self.add()
        children = self.expand(parent, [video("abcdefghI_2"), video(), video("abcdefghI_2")])
        self.assertEqual(len(self.queue.jobs), 3)
        self.assertEqual(children[0]["id"], children[2]["id"])
        self.assertEqual(self.queue.next_job()["id"], children[0]["id"])
        self.queue.apply_event(children[0], {"phase": "complete"})
        self.assertEqual(parent["completedCount"], 2)
        self.assertEqual(self.queue.next_job()["id"], children[1]["id"])
        restored = y.JobQueue(self.config)
        group = restored.jobs[0]
        self.assertEqual(group["childIDs"], parent["childIDs"])
        self.assertEqual(group["phase"], "downloading")
        self.assertNotEqual(restored.next_job()["kind"], "playlist")
        child = next(j for j in restored.jobs if j["id"] == children[1]["id"])
        restored.apply_event(child, {"phase": "complete"})
        self.assertEqual((group["phase"], group["completedCount"]), ("complete", 3))

    def test_failed_state_write_keeps_expansion_out_of_memory_and_disk(self):
        parent = self.add()
        before = copy.deepcopy(self.queue.jobs)
        disk = (self.root / "state" / "jobs.json").read_bytes()
        with patch.object(y, "private_json", side_effect=OSError("disk full")), self.assertRaises(OSError):
            self.queue.commit_expansion(parent, {"_playlistEntries": [video()], "title": "List"})
        self.assertEqual(self.queue.jobs, before)
        self.assertEqual((self.root / "state" / "jobs.json").read_bytes(), disk)

    def test_history_preflight_is_atomic(self):
        parent = self.add()
        self.queue.jobs.extend({"id": "old-" + str(i), "videoID": "old-" + str(i), "kind": "video", "phase": "complete"} for i in range(999))
        self.queue.save()
        before = copy.deepcopy(self.queue.jobs)
        with self.assertRaisesRegex(y.ImportErrorSafe, "1,000-item"):
            self.queue.commit_expansion(parent, {"_playlistEntries": [video()]})
        self.assertEqual(self.queue.jobs, before)

    def test_child_failure_does_not_stop_remaining_items_or_claim_complete(self):
        parent = self.add()
        first, second = self.expand(parent, [video(), video("abcdefghI_2")])
        self.queue.apply_event(first, {"phase": "failed", "error": "download failed"})
        self.assertEqual(parent["phase"], "downloading")
        self.assertEqual(self.queue.next_job()["id"], second["id"])
        self.queue.apply_event(second, {"phase": "complete"})
        self.assertEqual((parent["phase"], parent["completedCount"], parent["failedCount"]), ("partial", 1, 1))
        self.queue.mutate(parent["id"], "retry")
        self.assertEqual(first["phase"], "queued")
        self.assertEqual(second["phase"], "complete")
        self.queue.apply_event(first, {"phase": "complete"})
        self.assertEqual(parent["phase"], "complete")

    def test_parent_cancel_preserves_shared_and_independent_children(self):
        independent = self.add(VIDEO_URL)
        first, second = self.add(), self.add(SECOND)
        a, b, c = self.expand(first, [video(), video("abcdefghI_2"), video("abcdefghI_3")])
        self.expand(second, [video("abcdefghI_2")])
        self.queue.mutate(first["id"], "cancel")
        self.assertEqual(a["id"], independent["id"])
        self.assertEqual(a["phase"], "queued")
        self.assertEqual(b["phase"], "queued")
        self.assertEqual(c["phase"], "cancelled")
        self.queue.apply_event(a, {"phase": "complete"})
        self.queue.apply_event(b, {"phase": "complete"})
        self.assertEqual(first["phase"], "cancelled")
        self.assertEqual(second["phase"], "complete")
        self.queue.mutate(first["id"], "retry")
        self.assertEqual(c["phase"], "queued")

    def test_cancelled_expansion_and_stale_attempt_never_add_children(self):
        parent = self.add()
        self.queue.mutate(parent["id"], "cancel")
        self.expand(parent, [video()])
        self.assertEqual(len(self.queue.jobs), 1)
        self.queue.mutate(parent["id"], "retry")
        self.queue.apply_event(parent, {"_playlistEntries": [video()]}, attempt=0)
        self.assertEqual(len(self.queue.jobs), 1)

    def test_explicit_single_submission_protects_existing_playlist_child(self):
        parent = self.add()
        child = self.expand(parent, [video()])[0]
        self.assertFalse(child["independentlyRequested"])
        submitted, added = self.queue.add(VIDEO_URL)
        self.assertFalse(added)
        self.assertEqual(submitted["id"], child["id"])
        self.assertTrue(submitted["independentlyRequested"])
        self.queue.mutate(parent["id"], "cancel")
        self.assertEqual(child["phase"], "queued")

    def test_retry_reexpands_unavailable_and_cancels_removed_exclusive_child(self):
        parent = self.add()
        child = self.expand(parent, [video(), None])[0]
        self.queue.apply_event(child, {"phase": "failed"})
        self.queue.mutate(parent["id"], "retry")
        self.assertFalse(parent["_expanded"])
        replacement = self.expand(parent, [video("abcdefghI_2")])[0]
        self.assertEqual(child["phase"], "failed")
        self.assertNotIn(parent["id"], child["parentIDs"])
        self.assertEqual(self.queue.next_job()["id"], replacement["id"])

    def test_retry_waits_for_reexpansion_before_requeueing_old_failed_child(self):
        parent = self.add()
        child = self.expand(parent, [video(), None])[0]
        self.queue.apply_event(child, {"phase": "failed"})
        self.queue.mutate(parent["id"], "retry")
        self.assertEqual(child["phase"], "failed")
        self.queue.apply_event(parent, {"phase": "failed", "error": "Listing unavailable"})
        self.assertIsNone(self.queue.next_job())
        self.assertEqual((parent["completedCount"], parent["failedCount"]), (0, 1))
        self.queue.mutate(parent["id"], "retry")
        self.expand(parent, [video()])
        self.assertEqual(child["phase"], "queued")
        self.assertEqual(self.queue.next_job()["id"], child["id"])

    def test_playlist_counts_local_saves_separately_from_cloud_backups(self):
        parent = self.add()
        first, second = self.expand(parent, [video(), video("abcdefghI_2")])
        self.queue.apply_event(first, {"phase": "complete", "localPath": "/saved/a"})
        self.queue.apply_event(second, {"phase": "savedLocally", "localPath": "/saved/b"})
        self.assertEqual((parent["phase"], parent["localCount"], parent["completedCount"]),
                         ("savedLocally", 2, 1))
        self.assertEqual(self.queue.mutate(parent["id"], "retry")["phase"], "savedLocally")
        with patch.object(y, "backup_configured", return_value=True):
            self.queue.mutate(parent["id"], "retry")
        self.assertEqual((first["phase"], second["phase"], parent["phase"]),
                         ("complete", "queued", "downloading"))

    def test_completed_playlist_resubmission_refreshes_and_reuses_existing_child(self):
        parent = self.add()
        first = self.expand(parent, [video()])[0]
        self.queue.apply_event(first, {"phase": "complete"})
        submitted, added = self.queue.add(PLAYLIST)
        self.assertFalse(added)
        self.assertEqual(submitted["id"], parent["id"])
        self.assertEqual(parent["phase"], "queued")
        self.assertFalse(parent["_expanded"])
        old, new = self.expand(parent, [video(), video("abcdefghI_2")])
        self.assertEqual(old["id"], first["id"])
        self.assertEqual(len(self.queue.jobs), 3)
        self.assertEqual(old["phase"], "queued")  # Saved bytes will be re-verified.
        self.assertEqual(new["phase"], "queued")

    def test_complete_child_with_missing_file_cannot_complete_new_playlist(self):
        child = self.add(VIDEO_URL)
        self.queue.apply_event(child, {"phase": "complete", "localPath": str(self.root / "missing.mp4")})
        parent = self.add()
        reused = self.expand(parent, [video()])[0]
        self.assertEqual(reused["id"], child["id"])
        self.assertEqual(child["phase"], "queued")
        self.assertEqual((parent["phase"], parent["completedCount"]), ("downloading", 0))

    def test_complete_master_recheck_does_not_download_again(self):
        self.config["backupConfig"] = str(self.root / "fixture-provider.json")
        FakeDownloader.calls, FakeDownloader.info = [], None
        child = self.add(VIDEO_URL)
        local = y.download_video(child, self.config, lambda event: None, FakeDownloader, lambda *args: 4.0)
        self.queue.apply_event(child, {**local, "phase": "complete"})
        identity = catalog.identity(local["localPath"])
        parent = self.add()
        self.expand(parent, [video()])
        def verify(job, config, emit):
            return y.download_video(job, config, emit, lambda _: self.fail("Master was redownloaded"), lambda *args: 4.0)
        y.run_job(child, self.config, lambda event: self.queue.apply_event(child, event), verify, lambda *args: "a" * 64)
        self.assertEqual(parent["phase"], "complete")
        self.assertEqual(catalog.identity(local["localPath"]), identity)

    def test_soundcloud_track_identity_deduplicates_aliases(self):
        first, second = self.add(SOUNDCLOUD), self.add("https://soundcloud.com/artist/sets/second")
        a = self.expand(first, [audio("first", "123")])[0]
        b = self.expand(second, [audio("renamed", "123")])[0]
        self.assertEqual(a["id"], b["id"])
        self.assertEqual(a["kind"], "audio")
        self.assertEqual(len(a["parentIDs"]), 2)


if __name__ == "__main__":
    unittest.main()
