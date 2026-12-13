import tempfile
import time
import unittest
from pathlib import Path
from inbox import Inbox
from intake_worker import cycle
from partner_reconciliation import reconcile_queue
from project_order import request_id
from test_project_order import fixture as detail_fixture
from test_verify_event import fixture, encoded, sign, SECRET, ORDER


class DB:
    def __init__(self, enabled=True, admitted=True, result="advance"):
        self.enabled, self.present, self.result = enabled, admitted, result
        self.calls = []
    def admission_enabled(self):
        return True
    def partner_enabled(self):
        return self.enabled
    def admitted(self, oid, rid):
        return self.present and oid == str(ORDER) and rid == request_id(ORDER)
    def record_partner(self, *args):
        self.calls.append(args)
        return self.result


class Reader:
    def __init__(self, mode="platform"):
        self.mode = mode
        self.calls = []
    def detail(self, oid):
        self.calls.append(oid)
        return detail_fixture(self.mode)


class PartnerQueueTests(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.inbox = Inbox(Path(t.name))
        self.ts = int(time.time())

    def record(self, code=140, event_type="deliveryStatus"):
        raw = encoded(fixture(type=event_type, timestamp=self.ts,
                     data={"order_id": ORDER, "delivery_status": code}))
        self.inbox.record(raw, sign(raw), SECRET)
        return raw

    def test_old_unmatched_event_retained_in_review(self):
        self.record()
        db=DB(admitted=False)
        self.assertEqual(reconcile_queue(self.inbox,db,Reader(),clock=lambda:time.time()+901),{"status":"review"})
        self.assertEqual(self.inbox.counts()["review"],1)
        self.assertIsNotNone(self.inbox.original_native_event(str(ORDER),"deliveryStatus"))

    def test_confirmed_and_repeated(self):
        raw = self.record()
        db, reader = DB(), Reader()
        self.assertEqual(cycle(self.inbox, db, reader, enabled=True), {"status":"advance"})
        self.assertEqual(self.inbox.counts()["done"], 1)
        self.assertTrue(self.inbox.record(raw, sign(raw), SECRET)["duplicate"])
        self.assertEqual(cycle(self.inbox, db, reader, enabled=True), {"status":"empty"})
        self.assertEqual(len(db.calls), 1)

    def test_disabled_and_unadmitted_remain_pending(self):
        self.record()
        db, reader = DB(enabled=False), Reader()
        self.assertEqual(cycle(self.inbox, db, reader, enabled=True), {"status":"disabled"})
        self.assertEqual(self.inbox.counts()["pending"], 1)
        self.assertEqual(reader.calls, [])
        self.record(150)
        db.enabled, db.present = True, False
        self.assertEqual(cycle(self.inbox, db, reader, enabled=True), {"status":"not_admitted"})
        self.assertEqual(self.inbox.counts()["pending"], 2)
        self.assertEqual(db.calls, [])
        self.assertIsNone(self.inbox.pending_partner())

    def test_deferral_does_not_starve_next_event(self):
        self.record()
        db, reader = DB(admitted=False), Reader()
        self.assertEqual(cycle(self.inbox, db, reader, enabled=True), {"status":"not_admitted"})
        self.record(150)
        db.present = True
        self.assertEqual(cycle(self.inbox, db, reader, enabled=True), {"status":"advance"})
        self.assertEqual(self.inbox.counts()["pending"], 1)
        self.assertEqual(self.inbox.counts()["done"], 1)
        self.assertEqual(db.calls[0][3], 150)

    def test_review_retained_and_own_does_not_write(self):
        self.record()
        db = DB(result="review")
        self.assertEqual(cycle(self.inbox, db, Reader(), enabled=True), {"status":"review"})
        self.assertEqual(self.inbox.counts()["review"], 1)
        self.record(150)
        db.calls.clear()
        self.assertEqual(cycle(self.inbox, db, Reader("own"), enabled=True), {"status":"not_partner"})
        self.assertEqual(db.calls, [])
        self.assertEqual(self.inbox.counts()["done"], 1)


if __name__ == "__main__":
    unittest.main()
