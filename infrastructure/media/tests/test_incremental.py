import contextlib
import importlib.util
import io
import os
from pathlib import Path
import tempfile
import subprocess
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

import catalog as c
import incremental as inc
from test_catalog import FakeS3


class IncrementalTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name).resolve()
        self.client = FakeS3()
        self.backup = c.Store(self.client, "private", "https://backup.invalid", self.root / "shared", workers=1)
        self.state = self.root / "run"
        self.usage = lambda path: SimpleNamespace(free=100 * c.MIB)

    def tearDown(self):
        self.temp.cleanup()

    def selection(self, names, filename="selection.json"):
        entries = []
        for name in names:
            path = self.root / name
            if not path.exists():
                path.write_bytes((name + " original bytes").encode())
            entries.append({"id": path.stem, "kind": "video" if path.suffix == ".mkv" else "audio",
                            "title": path.stem, "path": str(path)})
        path = self.root / filename
        c.atomic_json(path, {"items": entries})
        return path

    def run_backup(self, selection, **kwargs):
        with contextlib.redirect_stdout(io.StringIO()):
            return inc.run(selection, self.backup, self.state, 10 * c.MIB, usage=self.usage, **kwargs)

    def fake_dataless(self, selected, active):
        original = Path.stat

        def info(path, *args, **kwargs):
            result = original(path, *args, **kwargs)
            if path == selected and active[0]:
                return SimpleNamespace(st_size=result.st_size, st_mode=result.st_mode,
                                       st_flags=inc.DATALESS, st_ino=result.st_ino, st_mtime_ns=result.st_mtime_ns)
            return result
        return patch.object(Path, "stat", info)

    def test_private_mkv_preserved_but_public_plan_rejects_it(self):
        selection = self.selection(["mix.mkv"])
        plan = c.build_backup_plan(selection)
        self.assertEqual(plan["objects"][0]["mimeType"], "video/x-matroska")
        self.assertEqual(plan["items"][0]["originalFilename"], "mix.mkv")
        with self.assertRaises(c.CatalogError), patch.object(c, "probe_media", side_effect=AssertionError("public MKV probed")):
            c.build_plan(selection, "https://media.example.com")
        self.assertTrue(self.run_backup(selection)["complete"])
        version = c.read_json(self.state / "result.json")["aggregateVersion"]
        restored = c.restore(self.backup, version, self.root / "restored", originals=True)
        self.assertEqual(Path(restored["objects"][0]["path"]).read_bytes(), (self.root / "mix.mkv").read_bytes())

    def test_insufficient_space_never_hydrates_hashes_or_uploads(self):
        selection = self.selection(["cloud.mkv"])
        path = self.root / "cloud.mkv"
        self.usage = lambda p: SimpleNamespace(free=10 * c.MIB)
        hydrate = Mock(side_effect=AssertionError("hydrated without room"))
        with self.fake_dataless(path, [True]), patch.object(inc, "build_backup_plan", side_effect=AssertionError("hashed placeholder")):
            result = self.run_backup(selection, hydrate=hydrate)
        self.assertEqual(result["status"], "needs-space")
        self.assertEqual(result["requiredFreeBytes"], 10 * c.MIB + path.stat().st_size)
        hydrate.assert_not_called()
        self.assertFalse(self.client.objects)
        source = c.read_json(next((self.state / "sources").glob("*.json")))
        self.assertTrue(source["wasDataless"])

    def test_resume_skips_completed_local_source_and_aggregate_waits_for_all(self):
        selection = self.selection(["first.mp3", "second.mkv"])
        original_upload = self.backup.upload

        def upload(obj, *args, **kwargs):
            result = original_upload(obj, *args, **kwargs)
            self.usage = lambda p: SimpleNamespace(free=0)
            return result

        # Usage closure changes after first upload, stopping before second read.
        usage = lambda p: self.usage(p)
        with patch.object(self.backup, "upload", side_effect=upload), contextlib.redirect_stdout(io.StringIO()):
            result = inc.run(selection, self.backup, self.state, 10 * c.MIB, usage=usage)
        self.assertEqual((result["status"], result["verifiedSources"]), ("needs-space", 1))
        self.assertFalse((self.state / "aggregate-snapshot.json").exists())
        self.assertEqual(len([k for bucket, k in self.client.objects if k.startswith("backups/")]), 1)
        (self.root / "first.mp3").unlink()  # Harness only: prove resume never reopens the completed source.
        self.usage = lambda p: SimpleNamespace(free=100 * c.MIB)
        self.assertTrue(self.run_backup(selection)["complete"])
        snapshot = c.read_json(self.state / "aggregate-snapshot.json")
        self.assertEqual(len(snapshot["items"]), 2)
        self.assertNotIn(str(self.root), c.canonical(snapshot).decode())

    def test_interrupted_upload_resumes_saved_plan_without_rehash(self):
        selection = self.selection(["resume.mkv"])
        self.client.fail_part = 1
        with self.assertRaises(ConnectionError):
            self.run_backup(selection)
        self.assertFalse((self.state / "aggregate-snapshot.json").exists())
        self.assertEqual(len(self.client.uploads), 1)
        with patch.object(inc, "build_backup_plan", side_effect=AssertionError("rehashed resumable plan")):
            self.assertTrue(self.run_backup(selection)["complete"])
        self.assertEqual(self.client.counter, 1)

    def test_multiple_base_plans_verify_remote_without_local_sources(self):
        bases = []
        for name in ("base-a.mp3", "base-b.mp3"):
            selected = self.selection([name], name + ".json")
            if name == "base-a.mp3":
                c.atomic_json(self.root / "bookmarks.json", {"bookmarks": [{"time": 12}]})
                contents = c.read_json(selected)
                contents["metadata"] = [{"name": "library", "path": str(self.root / "bookmarks.json")}]
                c.atomic_json(selected, contents)
            plan = c.build_backup_plan(selected)
            with contextlib.redirect_stdout(io.StringIO()):
                c.backup_originals(plan, self.backup)
            (self.root / name).unlink()
            bases.append(plan)
        (self.root / "bookmarks.json").unlink()
        selection = self.selection(["new.mkv"])
        result = self.run_backup(selection, base_plans=bases)
        self.assertTrue(result["complete"])
        self.assertEqual(len(c.read_json(self.state / "aggregate-snapshot.json")["items"]), 3)
        self.assertEqual(len(c.read_json(self.state / "aggregate-snapshot.json")["metadata"]), 1)

    def test_failed_hydration_resumes_same_source_before_advancing(self):
        selection = self.selection(["cloud.mkv", "later.mp3"])
        path = self.root / "cloud.mkv"
        dataless = [True]
        calls = []

        def hydrate(source, *args):
            calls.append(source)
            if len(calls) == 1:
                raise ConnectionError("interrupted provider read")
            dataless[0] = False

        with self.fake_dataless(path, dataless):
            with self.assertRaises(ConnectionError):
                self.run_backup(selection, hydrate=hydrate)
            self.assertEqual(c.read_json(self.state / "journal.json")["activeSource"], "items:cloud")
            self.assertFalse(self.client.objects)
            self.assertTrue(self.run_backup(selection, hydrate=hydrate)["complete"])
        self.assertEqual(calls, [path, path])

    def test_replacement_source_cannot_inherit_original_dataless_cleanup_permission(self):
        selection = self.selection(["cloud.mkv"])
        contents = c.read_json(selection)
        contents["items"][0]["provider"] = "icloud"
        c.atomic_json(selection, contents)
        path = self.root / "cloud.mkv"
        with self.fake_dataless(path, [True]), self.assertRaises(ConnectionError):
            self.run_backup(selection, hydrate=Mock(side_effect=ConnectionError("interrupted")))
        payload = path.read_bytes()
        path.unlink()
        path.write_bytes(payload)
        # Even same-length content at the same path must not inherit the previous
        # file's permission to restore its online-only state.
        with patch.object(inc.subprocess, "run", side_effect=AssertionError("replacement cleanup")), \
             self.assertRaisesRegex(c.CatalogError, "identity changed while hydration"):
            self.run_backup(selection, icloud_cache_helper="/fixture/helper")
        self.assertFalse(self.client.objects)

    def test_cli_shared_store_lock_prevents_work_from_another_run_directory(self):
        env = self.root / "credentials.env"
        env.write_text("CUE_TEST_ACCESS=fixture\nCUE_TEST_SECRET=fixture\n")
        env.chmod(0o600)
        config = self.root / "config.json"
        c.atomic_json(config, {"backup": {"accessKeyEnv": "CUE_TEST_ACCESS", "secretKeyEnv": "CUE_TEST_SECRET"}})
        script = Path(__file__).resolve().parents[3] / "scripts" / "media-private-incremental.py"
        with c.publisher_lock(self.backup.state):
            result = subprocess.run([sys.executable, str(script), "--selection", str(self.selection(["locked.mkv"])),
                                     "--config", str(config), "--env-file", str(env), "--state", str(self.state),
                                     "--store-state", str(self.backup.state)], capture_output=True, text=True, timeout=10)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Another publisher", result.stderr)
        self.assertFalse((self.state / "journal.json").exists())

    def test_missing_base_object_prevents_aggregate_after_individual_success(self):
        base = c.build_backup_plan(self.selection(["base.mp3"], "base.json"))
        with contextlib.redirect_stdout(io.StringIO()):
            c.backup_originals(base, self.backup)
        key = base["objects"][0]["key"]
        calls = 0
        verify = self.backup.verify

        def disappear(obj, *args, **kwargs):
            nonlocal calls
            if obj["key"] == key:
                calls += 1
                if calls == 2:
                    del self.client.objects[("private", key)]
            return verify(obj, *args, **kwargs)

        with patch.object(self.backup, "verify", side_effect=disappear), self.assertRaises(c.CatalogError):
            self.run_backup(self.selection(["new.mkv"]), base_plans=[base])
        self.assertFalse((self.state / "aggregate-snapshot.json").exists())
        self.assertEqual(c.read_json(self.state / "result.json")["verifiedSources"], 1)

    def test_optional_cleanup_receives_initial_state_only_after_verified_snapshot(self):
        selection = self.selection(["cloud.mkv"])
        contents = c.read_json(selection)
        contents["items"][0]["provider"] = "icloud"
        c.atomic_json(selection, contents)
        path = self.root / "cloud.mkv"
        dataless = [True]

        def hydrate(*args):
            dataless[0] = False

        def cleanup(command, **kwargs):
            source_state = c.read_json(command[3])
            receipt = c.read_json(command[4])
            self.assertTrue(source_state["wasDataless"])
            self.assertEqual(source_state["sourcePath"], str(path))
            self.assertEqual(source_state["sha256"], receipt["sha256"])
            self.assertEqual(source_state["sourceInode"], path.stat().st_ino)
            self.assertEqual(len([k for bucket, k in self.client.objects if k.startswith("backups/")]), 1)
            return SimpleNamespace(returncode=0)

        with self.fake_dataless(path, dataless), patch.object(inc.subprocess, "run", side_effect=cleanup) as helper:
            self.assertTrue(self.run_backup(selection, hydrate=hydrate, icloud_cache_helper="/fixture/helper")["complete"])
            helper.assert_called_once()
            self.assertTrue(self.run_backup(selection, icloud_cache_helper="/fixture/helper")["complete"])
            helper.assert_called_once()
        self.assertTrue(path.exists())

    def test_inventory_size_mismatch_stops_before_hydration_or_hashing(self):
        selected = self.selection(["cloud.mkv"])
        contents = c.read_json(selected)
        contents["items"][0]["expectedByteSize"] = 123456
        c.atomic_json(selected, contents)
        hydrate = Mock(side_effect=AssertionError("mismatched file hydrated"))
        with patch.object(inc, "build_backup_plan", side_effect=AssertionError("mismatched file hashed")), \
             self.assertRaisesRegex(c.CatalogError, "logical size differs"):
            self.run_backup(selected, hydrate=hydrate)
        hydrate.assert_not_called()
        self.assertFalse(self.client.objects)

    def test_dropbox_never_invokes_icloud_cleanup(self):
        selection = self.selection(["cloud.mkv"])
        contents = c.read_json(selection)
        contents["items"][0]["provider"] = "dropbox"
        c.atomic_json(selection, contents)
        dataless = [True]

        def hydrate(*args):
            dataless[0] = False

        with self.fake_dataless(self.root / "cloud.mkv", dataless), \
             patch.object(inc.subprocess, "run", side_effect=AssertionError("Dropbox cleanup requested")):
            self.assertTrue(self.run_backup(selection, hydrate=hydrate, icloud_cache_helper="/fixture/helper")["complete"])

    def test_selection_changes_and_conflicting_base_ids_are_rejected(self):
        selection = self.selection(["one.mp3"])
        self.run_backup(selection)
        changed = self.selection(["two.mp3"])
        with self.assertRaisesRegex(c.CatalogError, "Selection, base plan"):
            self.run_backup(changed)
        a = c.build_backup_plan(self.selection(["one.mp3"], "a.json"))
        b = c.build_backup_plan(self.selection(["two.mp3"], "b.json"))
        b["items"][0]["id"] = "one"
        portable = {k: b[k] for k in ("backupVersion", "items", "metadata")}
        portable["objects"] = [{k: obj[k] for k in ("key", "sha256", "byteSize", "mimeType")} for obj in b["objects"]]
        import hashlib
        b["version"] = hashlib.sha256(c.canonical(portable)).hexdigest()
        with self.assertRaisesRegex(c.CatalogError, "Conflicting recovery identity"):
            inc.merge_snapshots([a, b])

    def test_credentials_reject_shared_mode_and_symlink_without_exposing_values(self):
        env = self.root / "secret.env"
        env.write_text("CUE_TEST_ACCESS=fixture-only\nUNRELATED=ignored\n")
        env.chmod(0o644)
        with self.assertRaises(c.CatalogError):
            inc.load_credentials(env, {"CUE_TEST_ACCESS"})
        env.chmod(0o600)
        link = self.root / "linked.env"
        link.symlink_to(env)
        with self.assertRaises(OSError):
            inc.load_credentials(link, {"CUE_TEST_ACCESS"})
        with patch.dict(os.environ, {}, clear=False):
            inc.load_credentials(env, {"CUE_TEST_ACCESS"})
            self.assertEqual(os.environ["CUE_TEST_ACCESS"], "fixture-only")
        with self.assertRaises(c.CatalogError):
            inc.load_credentials(env, {"HOME"})

    def test_pause_during_source_finishes_verification_snapshot_and_cleanup_before_stopping(self):
        selection = self.selection(["first.mkv", "second.mkv"])
        contents = c.read_json(selection)
        contents["items"][0]["provider"] = "icloud"
        c.atomic_json(selection, contents)
        first, second = self.root / "first.mkv", self.root / "second.mkv"
        pause = self.root / "pause-requested"
        dataless = [True]
        events = []
        original_upload = self.backup.upload
        original_snapshot = self.backup.put_json_verified
        original_open = Path.open

        def hydrate(path, *args):
            self.assertEqual(path, first)
            dataless[0] = False
            events.append("hydrated")

        def upload(obj, *args, **kwargs):
            self.assertEqual(obj["path"], str(first))
            pause.touch()  # Request arrives while this source is in progress.
            events.append("pause-requested")
            result = original_upload(obj, *args, **kwargs)
            self.assertEqual(c.read_json(self.backup.state_path(obj["key"], "verified"))["sha256"], obj["sha256"])
            events.append("full-readback-verified")
            return result

        def snapshot(key, payload, *args, **kwargs):
            result = original_snapshot(key, payload, *args, **kwargs)
            self.assertEqual([item["id"] for item in payload["items"]], ["first"])
            events.append("immutable-snapshot-verified")
            return result

        def cleanup(command, **kwargs):
            journal = c.read_json(self.state / "journal.json")
            self.assertEqual(set(journal["completed"]), {"items:first"})
            snapshot_key = "backups/" + journal["completed"]["items:first"] + ".json"
            self.assertIn(("private", snapshot_key), self.client.objects)
            self.assertTrue(Path(command[4]).is_file())
            events.append("cache-handled")
            return SimpleNamespace(returncode=0)

        def no_second_open(path, *args, **kwargs):
            if path == second:
                raise AssertionError("next source opened after a pause request")
            return original_open(path, *args, **kwargs)

        with self.fake_dataless(first, dataless), patch.object(Path, "open", no_second_open), \
             patch.object(self.backup, "upload", side_effect=upload), \
             patch.object(self.backup, "put_json_verified", side_effect=snapshot), \
             patch.object(inc.subprocess, "run", side_effect=cleanup):
            result = self.run_backup(selection, hydrate=hydrate, icloud_cache_helper="/fixture/helper",
                                     pause_request_path=pause)
        self.assertEqual(result["status"], "paused")
        self.assertFalse(result["complete"])
        self.assertEqual(result["verifiedSources"], 1)
        self.assertEqual(result["nextSource"], "items:second")
        self.assertEqual(result["pauseRequestPath"], str(pause))
        self.assertEqual(result["pauseReason"], "request-file")
        self.assertEqual(events, ["hydrated", "pause-requested", "full-readback-verified",
                                  "immutable-snapshot-verified", "cache-handled"])
        self.assertTrue(pause.exists())
        self.assertFalse((self.state / "aggregate-snapshot.json").exists())
        saved = c.read_json(self.state / "journal.json")
        self.assertEqual(saved["cacheCleanup"]["items:first"], "requested-after-verified-snapshot")

        # Only synthetic fixture bytes are removed. A completed source must be
        # recoverable from its saved plan/receipt without reopening local bytes.
        first.unlink()
        pause.unlink()
        self.assertTrue(self.run_backup(selection, pause_request_path=pause,
                                        icloud_cache_helper="/fixture/helper")["complete"])
        self.assertEqual(self.client.counter, 2)
        self.assertEqual(len([key for bucket, key in self.client.put_calls if key.startswith("originals/")]), 2)
        self.assertEqual(len(c.read_json(self.state / "aggregate-snapshot.json")["items"]), 2)

    def test_existing_pause_request_starts_no_source_and_is_not_cleared(self):
        selection = self.selection(["cloud.mkv"])
        pause = self.root / "pause-requested"
        pause.write_text("operator request\n")
        hydrate = Mock(side_effect=AssertionError("paused source hydrated"))
        with patch.object(inc, "build_backup_plan", side_effect=AssertionError("paused source hashed")), \
             patch.object(self.backup, "upload", side_effect=AssertionError("paused source uploaded")):
            result = self.run_backup(selection, pause_request_path=pause, hydrate=hydrate)
        self.assertEqual((result["status"], result["verifiedSources"]), ("paused", 0))
        self.assertEqual(result["nextSource"], "items:cloud")
        self.assertEqual(pause.read_text(), "operator request\n")
        self.assertFalse(self.client.objects)
        self.assertFalse(list((self.state / "plans").glob("*.json")))
        self.assertFalse(list((self.state / "sources").glob("*.json")))
        hydrate.assert_not_called()

    def test_admission_margin_stops_dataless_source_before_hydration(self):
        selection = self.selection(["cloud.mkv"])
        path = self.root / "cloud.mkv"
        margin = 4 * c.MIB
        required = 10 * c.MIB + margin + path.stat().st_size
        self.usage = lambda p: SimpleNamespace(free=required - 1)
        hydrate = Mock(side_effect=AssertionError("source admitted without staging margin"))
        with self.fake_dataless(path, [True]), \
             patch.object(inc, "build_backup_plan", side_effect=AssertionError("unadmitted source hashed")):
            result = self.run_backup(selection, transient_margin_bytes=margin, hydrate=hydrate)
        self.assertEqual((result["status"], result["verifiedSources"]), ("needs-space", 0))
        self.assertEqual(result["requiredFreeBytes"], required)
        self.assertEqual(result["reserveBytes"], 10 * c.MIB)
        hydrate.assert_not_called()
        self.assertFalse(self.client.objects)

    def test_resident_source_admission_does_not_charge_its_allocated_size_again(self):
        selection = self.selection(["resident.mkv"])
        margin = 4 * c.MIB
        self.usage = lambda p: SimpleNamespace(free=10 * c.MIB + margin)
        hydrate = Mock(side_effect=AssertionError("resident source hydrated"))
        self.assertTrue(self.run_backup(selection, transient_margin_bytes=margin, hydrate=hydrate)["complete"])
        hydrate.assert_not_called()

    def test_admitted_hydration_consumes_margin_without_charging_it_or_size_again(self):
        selection = self.selection(["cloud.mkv"])
        path = self.root / "cloud.mkv"
        margin, reserve = 4 * c.MIB, 10 * c.MIB
        free = [reserve + margin + path.stat().st_size]
        self.usage = lambda p: SimpleNamespace(free=free[0])
        dataless = [True]

        def hydrate(source, reserve_bytes, usage):
            free[0] = reserve_bytes  # Simulate all admitted source/staging bytes allocated.
            self.assertTrue(inc.check_space(source, reserve_bytes, usage, hydrating=True,
                                             transient_margin_bytes=margin))
            dataless[0] = False

        with self.fake_dataless(path, dataless):
            self.assertTrue(self.run_backup(selection, transient_margin_bytes=margin, hydrate=hydrate)["complete"])
        self.assertEqual(self.client.counter, 1)

    def test_resumed_resident_plan_requires_margin_but_not_another_source_allocation(self):
        selection = self.selection(["resume.mkv"])
        margin, reserve = 4 * c.MIB, 10 * c.MIB
        self.client.fail_part = 1
        with self.assertRaises(ConnectionError):
            self.run_backup(selection, transient_margin_bytes=margin)
        self.assertEqual(self.client.counter, 1)
        self.usage = lambda p: SimpleNamespace(free=reserve + margin - 1)
        with patch.object(inc, "build_backup_plan", side_effect=AssertionError("resumable plan rehashed")):
            result = self.run_backup(selection, transient_margin_bytes=margin)
            self.assertEqual(result["status"], "needs-space")
            self.assertEqual(result["requiredFreeBytes"], reserve + margin)
            self.assertEqual(self.client.counter, 1)
            self.usage = lambda p: SimpleNamespace(free=reserve + margin)
            self.assertTrue(self.run_backup(selection, transient_margin_bytes=margin)["complete"])
        self.assertEqual(self.client.counter, 1)

    def test_low_reserve_during_admitted_hydration_still_stops_without_verifying(self):
        selection = self.selection(["cloud.mkv", "later.mp3"])
        path = self.root / "cloud.mkv"
        pause = self.root / "pause-requested"
        free = [100 * c.MIB]
        self.usage = lambda p: SimpleNamespace(free=free[0])

        def hydrate(source, reserve, usage):
            pause.touch()
            free[0] = reserve - 1
            inc.check_space(source, reserve, usage, hydrating=True, transient_margin_bytes=4 * c.MIB)

        with self.fake_dataless(path, [True]), \
             patch.object(inc, "build_backup_plan", side_effect=AssertionError("low-reserve source hashed")):
            result = self.run_backup(selection, hydrate=hydrate, pause_request_path=pause,
                                     transient_margin_bytes=4 * c.MIB)
        self.assertEqual((result["status"], result["verifiedSources"]), ("needs-space", 0))
        self.assertEqual(result["requiredFreeBytes"], 10 * c.MIB)
        self.assertFalse(self.client.objects)
        self.assertFalse(c.read_json(self.state / "journal.json")["completed"])

    def test_pause_request_does_not_hide_failed_full_sha_readback(self):
        selection = self.selection(["first.mkv", "second.mkv"])
        pause = self.root / "pause-requested"
        original_upload = self.backup.upload

        def upload(obj, *args, **kwargs):
            pause.touch()
            self.client.corrupt_get = True
            return original_upload(obj, *args, **kwargs)

        with patch.object(self.backup, "upload", side_effect=upload), \
             self.assertRaisesRegex(c.CatalogError, "Full readback verification failed"):
            self.run_backup(selection, pause_request_path=pause, transient_margin_bytes=4 * c.MIB)
        self.assertEqual(c.read_json(self.state / "result.json")["status"], "failed")
        self.assertFalse(c.read_json(self.state / "journal.json")["completed"])
        self.assertFalse([key for bucket, key in self.client.objects if key.startswith("backups/")])
        self.assertFalse(list(self.backup.state.rglob("*.verified.json")))

    def test_pause_request_does_not_hide_source_identity_change_during_hydration(self):
        selection = self.selection(["cloud.mkv", "later.mp3"])
        path = self.root / "cloud.mkv"
        pause = self.root / "pause-requested"
        dataless = [True]

        def hydrate(source, *args):
            pause.touch()
            initial = source.stat()
            os.utime(source, ns=(initial.st_mtime_ns, initial.st_mtime_ns + 1_000_000_000))
            dataless[0] = False

        with self.fake_dataless(path, dataless), \
             self.assertRaisesRegex(c.CatalogError, "identity changed while hydration"):
            self.run_backup(selection, hydrate=hydrate, pause_request_path=pause,
                            transient_margin_bytes=4 * c.MIB)
        self.assertEqual(c.read_json(self.state / "result.json")["status"], "failed")
        self.assertFalse(self.client.objects)

    def test_cli_rejects_invalid_margin_before_reading_config_or_credentials(self):
        script = Path(__file__).resolve().parents[3] / "scripts" / "media-private-incremental.py"
        for value in ("-1", "nan", "inf", "-inf", "bad"):
            with self.subTest(value=value):
                result = subprocess.run([sys.executable, str(script), "--selection", "missing-selection",
                    "--config", "missing-config", "--env-file", "missing-env", "--state", str(self.state),
                    "--store-state", str(self.backup.state), "--transient-margin-gib=" + value],
                    capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 2)
                self.assertIn("transient-margin-gib", result.stderr)
                self.assertNotIn("FileNotFoundError", result.stderr)
                self.assertFalse(self.state.exists())

    def test_cli_forwards_pause_and_margin_and_exits_with_distinct_paused_status(self):
        script = Path(__file__).resolve().parents[3] / "scripts" / "media-private-incremental.py"
        spec = importlib.util.spec_from_file_location("cue_incremental_cli_test", script)
        cli = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cli)
        pause = self.root / "pause-requested"
        args = [str(script), "--selection", "fixture-selection", "--config", "fixture-config",
                "--env-file", "fixture-env", "--state", str(self.state), "--store-state", str(self.backup.state),
                "--pause-request-file", str(pause), "--transient-margin-gib", "0.5", "--max-new-sources", "1"]
        config = {"backup": {"accessKeyEnv": "CUE_FIXTURE_ACCESS", "secretKeyEnv": "CUE_FIXTURE_SECRET"}}
        with patch.object(sys, "argv", args), patch.object(cli, "read_json", return_value=config), \
             patch.object(cli, "load_credentials") as credentials, \
             patch.object(cli, "stores_from_config", return_value=(self.backup,)), \
             patch.object(cli, "run", return_value={"status": "paused", "complete": False,
                                                    "verifiedSources": 1, "selectedSources": 2}) as run, \
             contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()), \
             self.assertRaises(SystemExit) as stopped:
            cli.main()
        self.assertEqual(stopped.exception.code, 3)
        self.assertEqual(Path(run.call_args.kwargs["pause_request_path"]), pause)
        self.assertEqual(run.call_args.kwargs["transient_margin_bytes"], 512 * c.MIB)
        self.assertEqual(run.call_args.kwargs["max_new_sources"], 1)
        credentials.assert_called_once()

    def test_source_limit_counts_new_verifications_only_and_final_resume_completes_aggregate(self):
        selection = self.selection(["first.mp3", "second.mp3", "third.mp3"])
        pause = self.root / "unused-pause-request"
        first = self.run_backup(selection, max_new_sources=1, pause_request_path=pause)
        self.assertEqual((first["status"], first["verifiedSources"]), ("paused", 1))
        self.assertEqual(first["pauseReason"], "source-limit")
        self.assertEqual(first["nextSource"], "items:second")
        self.assertFalse(pause.exists())
        self.assertEqual(self.client.counter, 1)
        self.assertFalse((self.state / "aggregate-snapshot.json").exists())
        (self.root / "first.mp3").unlink()  # Synthetic completed fixture only.

        second = self.run_backup(selection, max_new_sources=1, pause_request_path=pause)
        self.assertEqual((second["status"], second["verifiedSources"]), ("paused", 2))
        self.assertEqual(second["pauseReason"], "source-limit")
        self.assertEqual(second["nextSource"], "items:third")
        self.assertEqual(self.client.counter, 2)
        self.assertFalse((self.state / "aggregate-snapshot.json").exists())
        (self.root / "second.mp3").unlink()  # Synthetic completed fixture only.

        final = self.run_backup(selection, max_new_sources=1, pause_request_path=pause)
        self.assertTrue(final["complete"])
        self.assertEqual(final["verifiedSources"], 3)
        self.assertEqual(self.client.counter, 3)
        snapshot = c.read_json(self.state / "aggregate-snapshot.json")
        self.assertEqual([item["id"] for item in snapshot["items"]], ["first", "second", "third"])
        self.assertIn(("private", "backups/" + snapshot["version"] + ".json"), self.client.objects)

    def test_pause_after_final_source_defers_aggregate_until_explicit_resume(self):
        selection = self.selection(["only.mp3"])
        pause = self.root / "pause-requested"
        upload = self.backup.upload

        def request_pause(obj, *args, **kwargs):
            pause.touch()
            return upload(obj, *args, **kwargs)

        with patch.object(self.backup, "upload", side_effect=request_pause):
            result = self.run_backup(selection, pause_request_path=pause)
        self.assertEqual((result["status"], result["verifiedSources"]), ("paused", 1))
        self.assertEqual(result["pauseReason"], "request-file")
        self.assertIsNone(result["nextSource"])
        self.assertFalse((self.state / "aggregate-snapshot.json").exists())
        self.assertEqual(self.client.counter, 1)
        pause.unlink()
        (self.root / "only.mp3").unlink()  # Synthetic completed fixture only.
        self.assertTrue(self.run_backup(selection, pause_request_path=pause)["complete"])
        self.assertEqual(self.client.counter, 1)

    def test_cli_rejects_invalid_source_limit_before_reading_config_or_credentials(self):
        script = Path(__file__).resolve().parents[3] / "scripts" / "media-private-incremental.py"
        for value in ("0", "-1", "1.5", "nan", "bad"):
            with self.subTest(value=value):
                result = subprocess.run([sys.executable, str(script), "--selection", "missing-selection",
                    "--config", "missing-config", "--env-file", "missing-env", "--state", str(self.state),
                    "--store-state", str(self.backup.state), "--max-new-sources=" + value],
                    capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 2)
                self.assertIn("max-new-sources", result.stderr)
                self.assertNotIn("FileNotFoundError", result.stderr)
                self.assertFalse(self.state.exists())


if __name__ == "__main__":
    unittest.main()
