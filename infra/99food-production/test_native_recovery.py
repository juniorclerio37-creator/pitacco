import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch
from inbox import Inbox
from intake_worker import run_round
from native_recovery import recover
from project_order import request_id
from test_verify_event import fixture, encoded, sign, SECRET, ORDER
from test_project_order import fixture as detail_fixture
from partner_reconciliation import reconcile_queue

class DB:
    def __init__(self):self.calls=[];self.enabled=True
    def admission_enabled(self):return True
    def partner_enabled(self):return self.enabled
    def admitted(self,oid,rid):return oid==str(ORDER) and rid==request_id(ORDER)
    def query(self,sql):
        return [{"oid":str(ORDER),"rid":request_id(ORDER),"number":"12"}]
    def complete_native(self,*args):
        self.calls.append(("complete",args));return "advance"
    def record_partner(self,*args):
        self.calls.append(("partner",args));return "advance"
    def reconcile_cancel(self,*args):
        self.calls.append(("cancel",args));return {"status":"cancelled"}

class Reader:
    def __init__(self,status=400,mode="platform"):
        self.status=status;self.mode=mode;self.calls=0
    def detail(self,oid):
        self.calls+=1
        r=detail_fixture(self.mode)
        r["data"]["order_info"]["status"]=self.status
        return r

class NativeRecoveryTests(unittest.TestCase):
    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup)
        self.inbox=Inbox(Path(t.name));self.ts=int(time.time());self.db=DB()
    def record(self,kind,code=140,offset=0):
        data={"order_id":ORDER}
        if kind=="deliveryStatus":data["delivery_status"]=code
        raw=encoded(fixture(type=kind,timestamp=self.ts+offset,data=data))
        self.inbox.record(raw,sign(raw),SECRET)
    def test_terminal_without_finish_event(self):
        self.record("orderNew")
        self.assertEqual(recover(self.inbox,self.db,Reader(600))["status"],"advance")
        self.assertEqual(self.db.calls[0][0],"complete")
    def test_400_never_invents_departure(self):
        self.record("orderNew")
        self.assertEqual(recover(self.inbox,self.db,Reader())["status"],"no_delivery_evidence")
        self.assertEqual(self.db.calls,[])
    def test_delivery_event_recovered_even_if_already_done(self):
        self.record("deliveryStatus")
        row=self.inbox.pending_partner()
        self.inbox.finish_partner(row["body_sha256"],"done")
        self.assertEqual(recover(self.inbox,self.db,Reader())["status"],"advance")
        self.assertEqual(self.db.calls[0][1][3],140)
        self.assertEqual(recover(self.inbox,self.db,Reader())["status"],"empty")
    def test_official_cancellation(self):
        self.record("orderNew")
        self.assertEqual(recover(self.inbox,self.db,Reader(921))["status"],"cancelled")
    def test_own_never_advanced(self):
        self.record("deliveryStatus")
        self.assertEqual(recover(self.inbox,self.db,Reader(mode="own"))["status"],"review")
        self.assertEqual(self.db.calls,[])
    def test_temp_error_does_not_starve_next_event(self):
        self.record("deliveryStatus")
        self.record("deliveryStatus",150,1)
        class Bad:
            def detail(self,oid):raise RuntimeError("temporary")
        self.assertEqual(reconcile_queue(self.inbox,self.db,Bad())["status"],"deferred")
        self.assertEqual(reconcile_queue(self.inbox,self.db,Reader())["status"],"advance")
        self.assertEqual(self.inbox.counts()["done"],1)
    def test_round_isolates_failure(self):
        with patch("intake_worker.reconcile_queue",side_effect=RuntimeError), patch("intake_worker.reconcile",return_value={"status":"empty"}), patch("intake_worker.recover_native",return_value={"status":"advance"}):
            r=run_round(self.inbox,self.db,Reader(),enabled=True)
        self.assertEqual(r["lanes"],{"partner":"retry","cancel":"empty","order":"empty","recovery":"advance"})
    def test_disabled(self):
        self.db.enabled=False
        self.record("orderNew")
        self.assertEqual(recover(self.inbox,self.db,Reader())["status"],"disabled")
        self.assertEqual(self.db.calls,[])

if __name__=="__main__":unittest.main()
