"""Disk-pressure failures during Stream staging must never produce publishable receipts."""
import hashlib
import io
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from catalog import CatalogError, MIB, read_json
import stream


UID = "a" * 32


class ReadyAPI:
    def request(self, method, path):
        if path.endswith("/downloads"):
            return {"default": {"status": "ready", "url": "https://media.example.com/encode.mp4"}}
        return {"uid": UID, "readyToStream": True, "status": {"state": "ready"},
                "requireSignedURLs": False, "meta": {"cueItemID": "fixture"}}


class StagingSpaceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.output = Path(self.temporary.name)
        self.data = b"x" * (4 * MIB) + b"tail"
        self.size = len(self.data)
        self.reserve = stream.DEFAULT_RESERVE_BYTES

    def response(self, request, **kwargs):
        response = io.BytesIO(self.data)
        response.headers = {"ETag": '"version-1"', "Content-Length": str(self.size)}
        return response

    def assert_unprepared(self):
        for suffix in (".mp4", ".mp4.partial", ".json"):
            self.assertFalse((self.output / (UID + suffix)).exists())

    def test_default_reserve_prevents_download_before_opening_body(self):
        with patch("stream.urlopen", side_effect=self.response) as http, \
             patch("stream.shutil.disk_usage", return_value=SimpleNamespace(free=self.reserve + self.size - 1)):
            with self.assertRaises(stream.StreamNeedsSpace) as error:
                stream.prepare(ReadyAPI(), UID, self.output)
        self.assertEqual(error.exception.reserve_bytes, 20 * 1024**3)
        self.assertEqual(http.call_count, 1)
        self.assertEqual(http.call_args.args[0].get_method(), "HEAD")
        self.assert_unprepared()

    def test_concurrent_disk_use_discards_partial_then_retries_from_zero(self):
        remaining = self.size - 4 * MIB
        free = [self.reserve + self.size, self.reserve + self.size,
                self.reserve + remaining - 1]
        with patch("stream.urlopen", side_effect=self.response), \
             patch("stream.shutil.disk_usage", side_effect=[SimpleNamespace(free=n) for n in free]):
            with self.assertRaises(stream.StreamNeedsSpace):
                stream.prepare(ReadyAPI(), UID, self.output)
        self.assert_unprepared()
        with patch("stream.urlopen", side_effect=self.response) as http, \
             patch("stream.shutil.disk_usage", return_value=SimpleNamespace(free=self.reserve + self.size)):
            receipt = stream.prepare(ReadyAPI(), UID, self.output)
        get = http.call_args.args[0]
        self.assertEqual(get.get_method(), "GET")
        self.assertEqual(get.get_header("If-match"), '"version-1"')
        self.assertIsNone(get.get_header("Range"))
        self.assertEqual(Path(receipt["path"]).read_bytes(), self.data)
        self.assertEqual(receipt["sha256"], hashlib.sha256(self.data).hexdigest())
        self.assertEqual(read_json(self.output / (UID + ".json")), receipt)

    def test_reserve_checked_again_after_final_write_and_fsync(self):
        free = [self.reserve + self.size] * 3 + [self.reserve - 1]
        with patch("stream.urlopen", side_effect=self.response), \
             patch("stream.shutil.disk_usage", side_effect=[SimpleNamespace(free=n) for n in free]):
            with self.assertRaises(stream.StreamNeedsSpace):
                stream.prepare(ReadyAPI(), UID, self.output)
        self.assert_unprepared()

    def test_stale_partial_and_orphan_receipt_are_removed_before_preflight(self):
        (self.output / (UID + ".mp4.partial")).write_bytes(b"incomplete earlier attempt")
        (self.output / (UID + ".json")).write_text('{"stale":true}')

        def disk_usage(path):
            self.assert_unprepared()
            return SimpleNamespace(free=0)

        with patch("stream.urlopen", side_effect=self.response), \
             patch("stream.shutil.disk_usage", side_effect=disk_usage):
            with self.assertRaises(stream.StreamNeedsSpace):
                stream.prepare(ReadyAPI(), UID, self.output)
        self.assert_unprepared()

    def test_verified_prepared_file_can_be_reused_below_reserve(self):
        with patch("stream.urlopen", side_effect=self.response), \
             patch("stream.shutil.disk_usage", return_value=SimpleNamespace(free=self.reserve + self.size)):
            first = stream.prepare(ReadyAPI(), UID, self.output)
        with patch("stream.urlopen", side_effect=self.response) as http, \
             patch("stream.shutil.disk_usage", return_value=SimpleNamespace(free=0)) as usage:
            second = stream.prepare(ReadyAPI(), UID, self.output)
        self.assertEqual(first, second)
        usage.assert_not_called()
        self.assertEqual(http.call_count, 1)

    def test_write_failure_cannot_leave_receipt_or_complete_file(self):
        with patch("stream.urlopen", side_effect=self.response), \
             patch("stream.shutil.disk_usage", return_value=SimpleNamespace(free=self.reserve + self.size)), \
             patch("stream.os.fsync", side_effect=OSError("disk full")):
            with self.assertRaisesRegex(OSError, "disk full"):
                stream.prepare(ReadyAPI(), UID, self.output)
        self.assert_unprepared()

    def test_response_larger_than_head_cannot_consume_unbudgeted_bytes(self):
        self.size -= 1
        with patch("stream.urlopen", side_effect=self.response), \
             patch("stream.shutil.disk_usage", return_value=SimpleNamespace(free=self.reserve + self.size)):
            with self.assertRaisesRegex(CatalogError, "exceeded"):
                stream.prepare(ReadyAPI(), UID, self.output)
        self.assert_unprepared()


if __name__ == "__main__":
    unittest.main()
