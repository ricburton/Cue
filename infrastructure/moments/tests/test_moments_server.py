import http.client
import json
import sys
import tempfile
import threading
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import moments_server as ms  # noqa: E402

A = "0A3B2C1D-0000-4000-8000-000000000001"
B = "0A3B2C1D-0000-4000-8000-000000000002"
C = "0A3B2C1D-0000-4000-8000-000000000003"


def mark(identifier, video="catalog:mix-1", timestamp=61, created=780_000_000.25):
    return {"id": identifier, "videoIdentifier": video, "timestamp": timestamp, "createdAt": created}


def state(bookmarks=(), deleted=()):
    return {"schemaVersion": 1, "bookmarks": list(bookmarks), "deletedIDs": list(deleted)}


class MergeTests(unittest.TestCase):
    def test_union_is_idempotent_and_order_independent(self):
        one, two = state([mark(A)]), state([mark(B, timestamp=5)])
        self.assertEqual(ms.merged(one, two), ms.merged(two, one))
        self.assertEqual(ms.merged(one, one), ms.validated(one))

    def test_tombstone_wins_regardless_of_arrival_order(self):
        added, removed = state([mark(A)]), state(deleted=[A])
        for result in (ms.merged(added, removed), ms.merged(removed, added)):
            self.assertEqual(result["bookmarks"], [])
            self.assertEqual(result["deletedIDs"], [A])

    def test_uuid_case_is_normalised(self):
        result = ms.merged(state([mark(A.lower())]), state([mark(A)]))
        self.assertEqual([b["id"] for b in result["bookmarks"]], [A])

    def test_integer_and_float_numbers_are_the_same_record(self):
        self.assertEqual(len(ms.merged(state([mark(A, timestamp=61)]), state([mark(A, timestamp=61.0)]))["bookmarks"]), 1)

    def test_conflicting_record_is_rejected(self):
        with self.assertRaises(ms.ConflictingRecord):
            ms.merged(state([mark(A)]), state([mark(A, timestamp=62)]))

    def test_invalid_values_are_rejected(self):
        bad = [
            state([mark(A, video="")]),
            state([mark(A, video="a\nb")]),
            state([mark(A, video="x" * 1025)]),
            state([mark(A, timestamp=-1)]),
            state([mark(A, timestamp=True)]),
            state([mark(A, timestamp=float("inf"))]),
            state([{**mark(A), "extra": 1}]),
            state([mark("not-a-uuid")]),
            {"schemaVersion": 2, "bookmarks": [], "deletedIDs": []},
            {"bookmarks": [], "deletedIDs": []},
        ]
        for payload in bad:
            with self.assertRaises(ms.InvalidData, msg=payload):
                ms.validated(payload)

    def test_resending_a_large_library_is_accepted(self):
        big = state([mark(f"0A3B2C1D-0000-4000-8000-{i:012d}", timestamp=i) for i in range(6_000)])
        self.assertEqual(len(ms.merged(big, big)["bookmarks"]), 6_000)

    def test_revision_depends_only_on_content(self):
        one = ms.merged(state([mark(A), mark(B)]), state())
        two = ms.merged(state([mark(B)]), state([mark(A)]))
        self.assertEqual(ms.revision(one), ms.revision(two))
        self.assertEqual(len(ms.revision(one)), 64)


class StoreTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.store = ms.MomentsStore(self.directory.name)
        self.token = "k" * 64
        self.store.register(self.token)
        self.account = self.store.account_for(self.token)

    def tearDown(self):
        self.directory.cleanup()

    def test_unknown_or_malformed_keys_have_no_account(self):
        self.assertIsNotNone(self.account)
        self.assertIsNone(self.store.account_for("z" * 64))
        self.assertIsNone(self.store.account_for("short"))
        self.assertIsNone(self.store.account_for(None))

    def test_changes_persist_and_keep_a_snapshot(self):
        self.store.sync(self.account, state([mark(A)]))
        result = self.store.sync(self.account, state(deleted=[A]))
        self.assertEqual(result["bookmarks"], [])
        reopened = ms.MomentsStore(self.directory.name)
        self.assertEqual(reopened.load(self.account)["deletedIDs"], [A])
        snapshots = list((Path(self.directory.name) / "accounts" / self.account / "snapshots").glob("*.json"))
        self.assertEqual(len(snapshots), 1)
        self.assertEqual(json.loads(snapshots[0].read_text())["bookmarks"][0]["id"], A)

    def test_conflict_leaves_stored_state_unchanged(self):
        self.store.sync(self.account, state([mark(A)]))
        with self.assertRaises(ms.ConflictingRecord):
            self.store.sync(self.account, state([mark(A, timestamp=99)]))
        self.assertEqual(self.store.load(self.account)["bookmarks"][0]["timestamp"], 61)

    def test_concurrent_devices_converge(self):
        ids = [f"0A3B2C1D-0000-4000-8000-{i:012d}" for i in range(40)]
        threads = [threading.Thread(target=self.store.sync, args=(self.account, state([mark(i, timestamp=n)])))
                   for n, i in enumerate(ids)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(len(self.store.load(self.account)["bookmarks"]), 40)


class RestoreTests(unittest.TestCase):
    def test_deleted_moments_return_with_new_ids_and_no_duplicates(self):
        snapshot = state([mark(A), mark(B, timestamp=5)])
        current = ms.merged(state([mark(C, timestamp=5.2)]), state(deleted=[A, B]))
        result, added = ms.restored_state(current, snapshot)
        self.assertEqual(added, 1)  # B's second is already covered by C
        restored = [b for b in result["bookmarks"] if b["timestamp"] == 61][0]
        self.assertNotEqual(restored["id"], A)
        self.assertIn(A, result["deletedIDs"])
        # A device still holding A's tombstone keeps the restored copy.
        self.assertEqual(len(ms.merged(result, state(deleted=[A]))["bookmarks"]), 2)
        self.assertEqual(ms.restored_state(result, snapshot)[1], 0)


class ProgressTests(unittest.TestCase):
    def progress(self, **entries):
        return {"schemaVersion": 1, "entries": {k: {"position": p, "updatedAt": t} for k, (p, t) in entries.items()}}

    def test_last_writer_wins_per_media(self):
        phone = self.progress(**{"catalog:a": (600, 100), "catalog:b": (10, 300)})
        mac = self.progress(**{"catalog:a": (1200, 200), "catalog:b": (50, 250)})
        for result in (ms.merged_progress(phone, mac), ms.merged_progress(mac, phone)):
            self.assertEqual(result["entries"]["catalog:a"]["position"], 1200)
            self.assertEqual(result["entries"]["catalog:b"]["position"], 10)

    def test_invalid_progress_is_rejected(self):
        for bad in (self.progress(**{"catalog:a": (-1, 1)}), {"schemaVersion": 1, "entries": []},
                    {"schemaVersion": 1, "entries": {"x": {"position": 1}}}):
            with self.assertRaises(ms.InvalidData):
                ms.validated_progress(bad)

    def test_cap_keeps_newest(self):
        many = {"schemaVersion": 1, "entries": {f"catalog:{i}": {"position": 1, "updatedAt": i} for i in range(ms.MAX_PROGRESS + 5)}}
        result = ms.merged_progress({"schemaVersion": 1, "entries": {}}, {"schemaVersion": 1, "entries": {}})
        self.assertEqual(result["entries"], {})
        with self.assertRaises(ms.InvalidData):
            ms.validated_progress(many)


class NotesTests(unittest.TestCase):
    def notes(self, **entries):
        return {"schemaVersion": 1, "notes": {k: {"text": t, "updatedAt": u} for k, (t, u) in entries.items()}}

    def test_newest_name_wins_and_empty_clears(self):
        phone = self.notes(**{A: ("the drop", 100), B: ("", 300)})
        mac = self.notes(**{A: ("Moby drop", 200), B: ("sunrise", 250)})
        for result in (ms.merged_notes(phone, mac), ms.merged_notes(mac, phone)):
            self.assertEqual(result["notes"][A]["text"], "Moby drop")
            self.assertEqual(result["notes"][B]["text"], "")

    def test_invalid_notes_are_rejected(self):
        for bad in (self.notes(**{"not-a-uuid": ("x", 1)}), self.notes(**{A: ("x" * 121, 1)}),
                    self.notes(**{A: ("a\nb", 1)}), {"schemaVersion": 1, "notes": {A: {"text": "x"}}}):
            with self.assertRaises(ms.InvalidData):
                ms.validated_notes(bad)


class ListeningTests(unittest.TestCase):
    def log(self, updated, seconds):
        return {"updatedAt": updated, "days": {"2026-09-29": {"catalog:x": seconds}}, "titles": {"catalog:x": "Mix X"}}

    def test_each_device_keeps_its_newest_log(self):
        phone, mac = A, B
        first = {"schemaVersion": 1, "devices": {phone: self.log(10, 60), mac: self.log(10, 30)}}
        newer_phone = {"schemaVersion": 1, "devices": {phone: self.log(20, 120)}}
        stale_mac = {"schemaVersion": 1, "devices": {mac: self.log(5, 999)}}
        result = ms.merged_listening(ms.merged_listening(first, newer_phone), stale_mac)
        self.assertEqual(result["devices"][phone]["days"]["2026-09-29"]["catalog:x"], 120)
        self.assertEqual(result["devices"][mac]["days"]["2026-09-29"]["catalog:x"], 30)

    def test_a_full_map_drops_the_least_recent_devices(self):
        devices = {"%08X-0000-4000-8000-%012X" % (n, n): self.log(n, 1) for n in range(1, 21)}
        full = ms.merged_listening({"schemaVersion": 1, "devices": {}}, {"schemaVersion": 1, "devices": devices})
        newcomer = "FFFFFFFF-0000-4000-8000-000000000FFF"
        result = ms.merged_listening(full, {"schemaVersion": 1, "devices": {newcomer: self.log(99, 5)}})
        self.assertEqual(len(result["devices"]), 20)
        self.assertIn(newcomer, result["devices"])
        self.assertNotIn("00000001-0000-4000-8000-000000000001", result["devices"])
        ms.validated_listening(result)  # what is stored stays valid

    def test_a_bad_stored_log_is_rebuilt(self):
        with tempfile.TemporaryDirectory() as root:
            store = ms.MomentsStore(Path(root))
            path = Path(root) / "accounts" / "acct" / "listening.json"
            path.parent.mkdir(parents=True)
            path.write_text('{"schemaVersion": 1, "devices": {"nope": 1}}')
            result = store.sync_listening("acct", {"schemaVersion": 1, "devices": {A: self.log(5, 60)}})
            self.assertEqual(list(result["devices"]), [A])

    def test_invalid_logs_are_rejected(self):
        for bad in ({"schemaVersion": 1, "devices": {"nope": self.log(1, 1)}},
                    {"schemaVersion": 1, "devices": {A: {"updatedAt": 1, "days": {"29/09": {}}, "titles": {}}}},
                    {"schemaVersion": 1, "devices": {A: self.log(1, -5)}}):
            with self.assertRaises(ms.InvalidData):
                ms.validated_listening(bad)


class HTTPTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.token = "t" * 64
        ms.MomentsStore(self.directory.name).register(self.token)
        self.server = ms.make_server(self.directory.name, port=0)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.directory.cleanup()

    def post(self, body, token=None, path=ms.SYNC_PATH):
        connection = http.client.HTTPConnection("127.0.0.1", self.server.server_address[1], timeout=5)
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        headers = {"Content-Type": "application/json"}
        if token is not None:
            headers["Authorization"] = f"Bearer {token}"
        connection.request("POST", path, data, headers)
        response = connection.getresponse()
        try:
            return response.status, json.loads(response.read() or b"{}")
        finally:
            connection.close()

    def test_sync_round_trip_between_two_devices(self):
        status, phone = self.post(state([mark(A)]), self.token)
        self.assertEqual(status, 200)
        status, mac = self.post(state([mark(B, video="audio_catalog:mix-2")], deleted=[C]), self.token)
        self.assertEqual(status, 200)
        self.assertEqual({b["id"] for b in mac["bookmarks"]}, {A, B})
        self.assertEqual(mac["deletedIDs"], [C])
        self.assertRegex(mac["revision"], r"^[0-9a-f]{64}$")
        self.assertTrue(mac["backedUpAt"].endswith("Z"))
        status, again = self.post(state(), self.token)
        self.assertEqual(again["revision"], mac["revision"])

    def test_progress_round_trip(self):
        body = {"schemaVersion": 1, "entries": {"catalog:a": {"position": 90.5, "updatedAt": 800000000.0}}}
        status, result = self.post(body, self.token, path=ms.PROGRESS_PATH)
        self.assertEqual(status, 200)
        status, again = self.post({"schemaVersion": 1, "entries": {}}, self.token, path=ms.PROGRESS_PATH)
        self.assertEqual(again["entries"]["catalog:a"]["position"], 90.5)
        self.assertEqual(self.post(body, None, path=ms.PROGRESS_PATH)[0], 401)

    def test_notes_round_trip(self):
        body = {"schemaVersion": 1, "notes": {A.lower(): {"text": "Moby drop", "updatedAt": 800000000.0}}}
        self.assertEqual(self.post(body, self.token, path=ms.NOTES_PATH)[0], 200)
        status, again = self.post({"schemaVersion": 1, "notes": {}}, self.token, path=ms.NOTES_PATH)
        self.assertEqual(again["notes"][A]["text"], "Moby drop")

    def test_status_codes(self):
        self.assertEqual(self.post(state())[0], 401)
        self.assertEqual(self.post(state(), "u" * 64)[0], 401)
        self.assertEqual(self.post(b"{not json", self.token)[0], 400)
        self.assertEqual(self.post(state([mark(A)]), self.token, path="/v1/other")[0], 404)
        self.post(state([mark(A)]), self.token)
        self.assertEqual(self.post(state([mark(A, timestamp=1)]), self.token)[0], 409)

    def test_oversized_request_is_refused(self):
        connection = http.client.HTTPConnection("127.0.0.1", self.server.server_address[1], timeout=5)
        connection.putrequest("POST", ms.SYNC_PATH)
        connection.putheader("Authorization", f"Bearer {self.token}")
        connection.putheader("Content-Length", str(ms.MAX_REQUEST_BYTES + 1))
        connection.endheaders()
        self.assertEqual(connection.getresponse().status, 413)
        connection.close()


if __name__ == "__main__":
    unittest.main()
