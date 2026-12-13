import tempfile
import time
import unittest
from pathlib import Path
from inbox import Inbox
from intake_worker import cycle
from test_verify_event import fixture,encoded,sign,SECRET
from test_reconcile_cancel_event import DB
from test_plan_event import Reader

class CancelQueueTests(unittest.TestCase):
    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup)
        self.inbox=Inbox(Path(t.name))
        self.raw=encoded(fixture(type="orderCancel",timestamp=int(time.time())))
        self.inbox.record(self.raw,sign(self.raw),SECRET)
    def test_disabled_keeps_event(self):
        db=DB(enabled=False)
        reader=Reader(921)
        self.assertEqual(cycle(self.inbox,db,reader,enabled=True),{"status":"disabled"})
        self.assertEqual(self.inbox.counts()["pending"],1)
        self.assertEqual(reader.calls,[])
    def test_confirmed_cancellation_consumed_once(self):
        db=DB()
        reader=Reader(921)
        self.assertEqual(cycle(self.inbox,db,reader,enabled=True),{"status":"cancelled"})
        self.assertEqual(self.inbox.counts()["done"],1)
        self.assertTrue(self.inbox.record(self.raw,sign(self.raw),SECRET)["duplicate"])
        self.assertEqual(cycle(self.inbox,db,reader,enabled=True),{"status":"empty"})
        self.assertEqual(len(db.calls),1)
    def test_deferred_does_not_block_following_event(self):
        db=DB()
        self.assertEqual(cycle(self.inbox,db,Reader(400),enabled=True),{"status":"deferred"})
        self.assertEqual(self.inbox.counts()["pending"],1)
        self.assertIsNone(self.inbox.pending_cancel())
        raw=encoded(fixture(type="orderCancel",timestamp=int(time.time())+1))
        self.inbox.record(raw,sign(raw),SECRET)
        self.assertEqual(cycle(self.inbox,db,Reader(921),enabled=True),{"status":"cancelled"})
        self.assertEqual(self.inbox.counts()["pending"],1)
    def test_review_preserves_event(self):
        self.assertEqual(cycle(self.inbox,DB(result="review"),Reader(921),enabled=True),{"status":"review"})
        self.assertEqual(self.inbox.counts()["review"],1)

if __name__=="__main__":
    unittest.main()
