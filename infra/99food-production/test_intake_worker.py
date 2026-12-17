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

class ScopedIntakeRetryTests(unittest.TestCase):
    def fixtures(self):
        import json,hashlib
        from test_multishop_admission import scope
        from test_scoped_operational_admission import event
        sc=scope(1);row=event(sc);e=json.loads(row["payload"])
        e["timestamp"]=int(time.time());raw=json.dumps(e).encode()
        row.update(payload=raw,provider_timestamp=e["timestamp"],body_sha256=hashlib.sha256(raw).hexdigest())
        class Queue:
            scope=sc
            def __init__(self):self.deferred=[];self.finished=[]
            def defer_order(self,d):self.deferred.append(d)
            def finish_order(self,d,state):self.finished.append((d,state));return True
        class Database:
            scope=sc
            def __init__(self):self.saved=False;self.writes=0
            def admitted(self,*args):return self.saved
            def operational_enabled(self):return True
            def admit(self,*args):self.writes+=1
            def admit_operational(self,*args):self.writes+=1
        class ScopedReader:
            scope=sc
        return sc,row,Queue(),Database(),ScopedReader()

    def test_temporarily_changed_official_detail_defers_without_commit(self):
        from unittest.mock import patch
        from intake_worker import process_order
        sc,row,q,db,r=self.fixtures()
        with patch("intake_worker.process_new_order",return_value={"status":"review"}), patch("intake_worker.process_operational",return_value={"status":"review","reason":"provider_detail_changed"}):
            self.assertEqual(process_order(row,q,db,r,scope=sc),{"status":"deferred"})
        self.assertEqual(q.deferred,[row["body_sha256"]])
        self.assertEqual(q.finished,[])
        self.assertEqual(db.writes,0)

    def test_uncertain_commit_checks_dedup_before_retry(self):
        from unittest.mock import patch
        from intake_worker import process_order
        sc,row,q,db,r=self.fixtures()
        def unconfirmed(*args,**kwargs):
            args[2]("synthetic");db.saved=True
            raise RuntimeError("commit_response_lost")
        with patch("intake_worker.process_new_order",return_value={"status":"review"}), patch("intake_worker.process_operational",side_effect=unconfirmed) as op:
            self.assertEqual(process_order(row,q,db,r,scope=sc),{"status":"deferred"})
            self.assertEqual(process_order(row,q,db,r,scope=sc),{"status":"duplicate"})
        self.assertEqual(op.call_count,1)
        self.assertEqual(db.writes,1)
        self.assertEqual(q.finished,[(row["body_sha256"],"done")])

    def test_original_content_conflict_stays_review(self):
        from unittest.mock import patch
        from intake_worker import process_order
        sc,row,q,db,r=self.fixtures()
        with patch("intake_worker.process_new_order",return_value={"status":"review"}), patch("intake_worker.process_operational",return_value={"status":"review","reason":"original_content_conflict"}):
            self.assertEqual(process_order(row,q,db,r,scope=sc),{"status":"review"})
        self.assertEqual(q.finished,[(row["body_sha256"],"review")])
        self.assertEqual(q.deferred,[])

if __name__=="__main__":
    unittest.main()
