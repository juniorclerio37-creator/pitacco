"""Secondary admission must not fall back after an ambiguous write."""
import unittest
from unittest.mock import patch
from intake_worker import process_order
from test_multishop_admission import scope,event

class Inbox:
    def __init__(self,s):self.scope=s;self.deferred=[];self.finished=[]
    def defer_order(self,d):self.deferred.append(d)
    def finish_order(self,d,state):self.finished.append((d,state));return True

class DB:
    def __init__(self,s):self.scope=s;self.saved=False;self.normal_calls=0;self.operational_calls=0
    def admitted(self,oid,rid):return self.saved
    def admit(self,*args):
        self.normal_calls+=1;self.saved=True
        raise ValueError("response_unconfirmed")
    def operational_enabled(self):return True
    def admit_operational(self,*args):
        self.operational_calls+=1;self.saved=True
        raise ValueError("response_unconfirmed")

class Reader:
    def __init__(self,s):self.scope=s

class AmbiguousAdmissionTests(unittest.TestCase):
    def test_normal_write_uncertain_defers_and_recovers_durable_commit(self):
        for i in (1,2,3):
            s=scope(i);row=event(s);db=DB(s);inbox=Inbox(s);reader=Reader(s)
            def normal(row,reader,admit,**kw):return admit()
            with patch("intake_worker.process_new_order",side_effect=normal),patch("intake_worker.process_operational") as fallback:
                self.assertEqual(process_order(row,inbox,db,reader,scope=s),{"status":"deferred"})
                fallback.assert_not_called()
                self.assertEqual(process_order(row,inbox,db,reader,scope=s),{"status":"duplicate"})
            self.assertEqual((db.normal_calls,db.operational_calls),(1,0))
            self.assertEqual(inbox.deferred,[row["body_sha256"]])
            self.assertEqual(inbox.finished,[(row["body_sha256"],"done")])
    def test_operational_write_uncertain_also_defers(self):
        s=scope(2);row=event(s);db=DB(s);inbox=Inbox(s);reader=Reader(s)
        def operational(row,reader,admit,**kw):return admit()
        with patch("intake_worker.process_new_order",return_value={"status":"review"}),patch("intake_worker.process_operational",side_effect=operational):
            self.assertEqual(process_order(row,inbox,db,reader,scope=s),{"status":"deferred"})
            self.assertEqual(process_order(row,inbox,db,reader,scope=s),{"status":"duplicate"})
        self.assertEqual((db.normal_calls,db.operational_calls),(0,1))
    def test_malformed_evidence_is_review_not_uncertain_write(self):
        s=scope(1);row=event(s);db=DB(s);inbox=Inbox(s);reader=Reader(s)
        with patch("intake_worker.process_new_order",side_effect=ValueError("bad_projection")),patch("intake_worker.process_operational",side_effect=ValueError("bad_evidence")):
            self.assertEqual(process_order(row,inbox,db,reader,scope=s),{"status":"review"})
        self.assertEqual(inbox.deferred,[])
        self.assertEqual(inbox.finished,[(row["body_sha256"],"review")])
