"""Delivery orchestration regressions without provider access or credentials."""
import argparse
import contextlib
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import catalog


script = Path(__file__).resolve().parents[3] / "scripts" / "media-delivery-run.py"
spec = importlib.util.spec_from_file_location("media_delivery_run", script)
delivery = importlib.util.module_from_spec(spec)
spec.loader.exec_module(delivery)


class DeliveryRunTests(unittest.TestCase):
    def test_audio_only_needs_no_stream_access_and_normal_resume_retains_published_items(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            state = root / "state"
            state.mkdir()
            existing_video = {"id": "video-ready", "kind": "video", "title": "Ready video", "streamUID": "old-uid"}
            audio = {"id": "audio", "kind": "audio", "title": "Audio"}
            waiting_video = {"id": "video-waiting", "kind": "video", "title": "Waiting video"}
            selected = [existing_video, audio, waiting_video]
            approved = {"items": [], "objects": []}
            for index, item in enumerate(selected):
                key = "originals/" + item["id"]
                approved["items"].append({**item, "originalKey": key})
                approved["objects"].append({"key": key, "sha256": str(index) * 64, "byteSize": 5, "mimeType": item["kind"] + "/fixture"})
            config_path = root / "config.json"
            # Intentionally omit the entire Stream configuration and credentials.
            catalog.atomic_json(config_path, {"publicBaseURL": "https://media.example.com"})
            catalog.atomic_json(root / "originals.json", approved)
            catalog.atomic_json(root / "selection.json", {"items": selected})
            catalog.atomic_json(state / "ready.json", {existing_video["id"]: existing_video})
            catalog.atomic_json(state / "result.json", {"publishedIDs": [existing_video["id"]], "complete": False})
            env = root / "empty.env"
            env.write_text("")
            verified = root / "verified.json"
            verified.write_text("{}")
            args = argparse.Namespace(config=str(config_path), originals_plan=str(root / "originals.json"),
                                      selection=str(root / "selection.json"), env_file=str(env),
                                      state=str(state), backup_state=str(root / "backup"),
                                      audio_only=True, once=True, interval=30)
            primary, backup = Mock(), Mock()
            backup.state_path.return_value = verified

            def stores(config, state, roles):
                return (primary if roles == ("primary",) else backup,)

            def plan(path, base):
                return {"manifest": {"schemaVersion": 1, "version": "test-version", **catalog.read_json(path)}}

            with contextlib.redirect_stdout(io.StringIO()), \
                 patch.object(delivery, "stores_from_config", side_effect=stores), \
                 patch.object(delivery, "backup_snapshot", return_value={}), \
                 patch.object(delivery, "build_plan", side_effect=plan), \
                 patch.object(delivery, "publish", return_value="test-version") as publish, \
                 patch.object(delivery, "check_public"), \
                 patch.object(delivery, "StreamAPI") as stream_api, \
                 patch.object(delivery, "ingest", return_value=[{"uid": "new-uid"}]) as ingest, \
                 patch.object(delivery, "prepare", return_value=waiting_video) as prepare:
                delivery.run(args)
                stream_api.assert_not_called()
                ingest.assert_not_called()
                prepare.assert_not_called()
                self.assertEqual([call.args[0]["key"] for call in backup.verify.call_args_list], ["originals/audio"])
                report = catalog.read_json(state / "result.json")
                self.assertFalse(report["complete"])
                self.assertEqual((report["publishedItems"], report["expectedItems"]), (2, 3))
                ready = catalog.read_json(state / "ready.json")
                self.assertEqual(ready["video-ready"], existing_video)
                self.assertEqual(set(ready), {"audio", "video-ready"})

                # Resume using the SAME state directory with Stream available.
                catalog.atomic_json(config_path, {"publicBaseURL": "https://media.example.com",
                                                  "stream": {"accountID": "fixture", "tokenEnv": "CUE_TEST_STREAM_TOKEN"}})
                api = stream_api.return_value
                api.request.side_effect = [{}, {"readyToStream": True, "status": {"state": "ready"}}, {"default": {"status": "ready"}}]
                args.audio_only = False
                prepare.side_effect = delivery.StreamNeedsSpace(1, 10, delivery.DEFAULT_RESERVE_BYTES)
                with patch.dict(delivery.os.environ, {"CUE_TEST_STREAM_TOKEN": "fixture-token"}):
                    delivery.run(args)
                self.assertEqual(catalog.read_json(state / "ready.json"), ready)
                self.assertFalse(catalog.read_json(state / "result.json")["complete"])
                self.assertEqual(publish.call_count, 1)
                self.assertEqual(prepare.call_args.kwargs["reserve_bytes"], 20 * 1024**3)

                # Space becoming available resumes the same catalog without omissions.
                stream_api.reset_mock()
                prepare.side_effect = None
                api.request.side_effect = [{}, {"readyToStream": True, "status": {"state": "ready"}}, {"default": {"status": "ready"}}]
                backup.verify.reset_mock()
                with patch.dict(delivery.os.environ, {"CUE_TEST_STREAM_TOKEN": "fixture-token"}):
                    delivery.run(args)
                stream_api.assert_called_once_with("fixture", "fixture-token")
                self.assertEqual([call.args[0]["key"] for call in backup.verify.call_args_list], ["originals/video-waiting"])
                report = catalog.read_json(state / "result.json")
                self.assertTrue(report["complete"])
                self.assertEqual((report["publishedItems"], report["expectedItems"]), (3, 3))
                self.assertEqual(set(report["publishedIDs"]), {item["id"] for item in selected})
                self.assertEqual(catalog.read_json(state / "ready.json")["audio"], ready["audio"])
                self.assertEqual(publish.call_count, 2)


if __name__ == "__main__":
    unittest.main()
