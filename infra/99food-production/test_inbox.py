import os
import sqlite3
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from inbox import Inbox, InboxUnavailable
from test_verify_event import fixture, encoded, sign, SECRET, ORDER
from verify_event import InvalidEvent


class InboxTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.inbox = Inbox(self.root)
        self.raw = encoded(fixture())

    def record(self):
        return self.inbox.record(self.raw, sign(self.raw), SECRET)

    def test_commit_reopen_and_exact_retry(self):
        self.assertEqual(self.record(), {"recorded": True, "duplicate": False})
        self.inbox = Inbox(self.root)
        self.assertEqual(self.record(), {"recorded": True, "duplicate": True})
        self.assertEqual(self.inbox.counts(), {"pending": 1, "review": 0, "done": 0})
        with sqlite3.connect(self.inbox.path) as db:
            self.assertEqual(db.execute("SELECT order_id,payload FROM production_inbox").fetchone(),
                             (str(ORDER), self.raw))

    def test_invalid_signature_and_scope_never_persist(self):
        with self.assertRaises(InvalidEvent):
            self.inbox.record(self.raw, "0"*32, SECRET)
        raw = encoded(fixture(app_shop_id="10001"))
        with self.assertRaises(InvalidEvent):
            self.inbox.record(raw, sign(raw), SECRET)
        self.assertEqual(self.inbox.counts()["pending"], 0)

    def test_retries_concurrent(self):
        with ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(lambda _: self.record(), range(8)))
        self.assertEqual(sum(not r["duplicate"] for r in results), 1)
        self.assertEqual(self.inbox.counts()["pending"], 1)

    def test_capacity_does_not_drop_prior_event(self):
        self.record()
        raw = encoded(fixture(type="orderReady"))
        with patch("inbox.MAX_PENDING", 1):
            with self.assertRaises(InboxUnavailable):
                self.inbox.record(raw, sign(raw), SECRET)
            self.assertTrue(self.record()["duplicate"])
        self.assertEqual(self.inbox.counts()["pending"], 1)

    def test_distinct_events_same_order_preserved(self):
        self.record()
        raw = encoded(fixture(type="orderReady"))
        self.assertFalse(self.inbox.record(raw, sign(raw), SECRET)["duplicate"])
        self.assertEqual(self.inbox.counts()["pending"], 2)

    def test_database_requires_private_mode(self):
        os.chmod(self.inbox.path, 0o644)
        with self.assertRaises(InboxUnavailable):
            self.inbox.counts()

    def test_symlink_database_refused(self):
        self.inbox.path.unlink()
        other = self.root / "other"
        other.touch(mode=0o600)
        self.inbox.path.symlink_to(other)
        with self.assertRaises(InboxUnavailable):
            Inbox(self.root)


if __name__ == "__main__":
    unittest.main()
