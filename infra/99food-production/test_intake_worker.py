import tempfile
import time
import unittest
from pathlib import Path
from inbox import Inbox
from intake_worker import cycle
from test_verify_event import fixture,encoded,sign,SECRET,ORDER
from test_pitacco_receipt import simple
from project_order import request_id

class DB:
    def __init__(self,enabled=True):
        self.enabled=enabled;self.saved=False;self.calls=0
    def admission_enabled(self):return self.enabled
    def admitted(self,oid,rid):return self.saved and oid==str(ORDER) and rid==request_id(ORDER)
    def admit(self,*args):
        self.calls+=1;self.saved=True
        return {"status":"admitted"}

class Reader:
    def __init__(self):self.calls=0
    def detail(self,oid):
        self.calls+=1;return simple()

class IntakeTests(unittest.TestCase):
    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup)
        self.inbox=Inbox(Path(t.name))
        self.raw=encoded(fixture(timestamp=int(time.time())))
        self.inbox.record(self.raw,sign(self.raw),SECRET)
    def test_disabled_keeps_pending(self):
        self.assertEqual(cycle(self.inbox,DB(False),Reader(),enabled=True)["status"],"disabled")
        self.assertEqual(self.inbox.counts()["pending"],1)
    def test_durable_admission(self):
        db=DB();reader=Reader()
        self.assertEqual(cycle(self.inbox,db,reader,enabled=True)["status"],"admitted")
        self.assertEqual((db.calls,reader.calls),(1,2))
        self.assertEqual(self.inbox.counts()["done"],1)
        self.assertTrue(self.inbox.record(self.raw,sign(self.raw),SECRET)["duplicate"])
        self.assertEqual(cycle(self.inbox,db,reader,enabled=True)["status"],"empty")
    def test_crash_after_commit_recovers_without_provider(self):
        db=DB();db.saved=True
        reader=Reader()
        self.assertEqual(cycle(self.inbox,db,reader,enabled=True)["status"],"duplicate")
        self.assertEqual((db.calls,reader.calls),(0,0))
        self.assertEqual(self.inbox.counts()["done"],1)
    def test_unsupported_order_does_not_block_later_order(self):
        reader=Reader(); db=DB()
        other=encoded(fixture(timestamp=int(time.time())+1))
        self.inbox.record(other,sign(other),SECRET)
        class Bad:
            def detail(self,oid):raise ValueError("unsupported_fixture")
        self.assertEqual(cycle(self.inbox,db,Bad(),enabled=True)["status"],"review")
        self.assertEqual(self.inbox.counts()["review"],1)
        self.assertEqual(cycle(self.inbox,db,reader,enabled=True)["status"],"admitted")

    def test_temporary_failure_defers_instead_of_blocking(self):
        db=DB()
        other=encoded(fixture(timestamp=int(time.time())+1))
        self.inbox.record(other,sign(other),SECRET)
        class Bad:
            def detail(self,oid):raise RuntimeError("temporary_fixture")
        self.assertEqual(cycle(self.inbox,db,Bad(),enabled=True)["status"],"deferred")
        self.assertEqual(self.inbox.counts()["pending"],2)
        self.assertEqual(cycle(self.inbox,db,Reader(),enabled=True)["status"],"admitted")

    def test_other_events_are_not_discarded(self):
        raw=encoded(fixture(type="orderReady",timestamp=int(time.time())))
        self.inbox.record(raw,sign(raw),SECRET)
        db=DB();db.saved=True
        cycle(self.inbox,db,Reader(),enabled=True)
        self.assertEqual(self.inbox.counts()["pending"],1)
        self.assertEqual(cycle(self.inbox,db,Reader(),enabled=True)["status"],"empty")

if __name__=="__main__":
    unittest.main()
