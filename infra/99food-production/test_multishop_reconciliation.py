import hashlib
import json
import unittest
from test_multishop_admission import scope,event
from test_partner_reconciliation import DB as PartnerDB,Reader as PartnerReader
from test_reconcile_cancel_event import DB as CancelDB
from test_project_order import ORDER,fixture
from partner_reconciliation import reconcile_partner
from reconcile_cancel_event import reconcile
from project_order import request_id
from database_adapter import Database

def event_for(s,kind):
    row=event(s); data=json.loads(row["payload"]);data["type"]=kind
    if kind=="deliveryStatus":data["data"]["delivery_status"]=140
    row["payload"]=json.dumps(data).encode()
    row["event_type"]=kind
    row["body_sha256"]=hashlib.sha256(row["payload"]).hexdigest()
    return row

class Reader:
    def __init__(self,s,status,mode):
        self.scope=s;self.status=status;self.mode=mode;self.calls=[]
    def detail(self,oid):
        self.calls.append(oid)
        f=fixture(self.mode);o=f["data"]["order_info"]
        o.update(status=self.status,shop={"shop_id":self.scope.shop_id,"app_shop_id":self.scope.app_shop_id})
        return f

class ReconciliationTest(unittest.TestCase):
    def test_cancel_and_native_events_bind_request_to_account(self):
        for s in (scope(1),scope(2),scope(3)):
            db=CancelDB();db.scope=s
            r=Reader(s,921,"own")
            self.assertEqual(reconcile(event_for(s,"orderCancel"),db,r,enabled=True,scope=s,clock=lambda:1797160000)["status"],"cancelled")
            self.assertEqual(db.calls[0][1],request_id(ORDER,scope=s))
            db=PartnerDB();db.scope=s
            r=Reader(s,400,"platform")
            self.assertEqual(reconcile_partner(event_for(s,"deliveryStatus"),db,r,enabled=True,scope=s,clock=lambda:1797160000)["status"],"advance")
            self.assertEqual(db.calls[0][1],request_id(ORDER,scope=s))
            r.status=600
            self.assertEqual(reconcile_partner(event_for(s,"orderFinish"),db,r,enabled=True,scope=s,clock=lambda:1797160000)["status"],"advance")
            self.assertEqual(db.calls[-1][1],request_id(ORDER,scope=s))
    def test_wrong_reader_and_db_do_not_call_provider(self):
        a,b=scope(1),scope(2)
        db=CancelDB();db.scope=a;r=Reader(b,921,"own")
        with self.assertRaises(ValueError):reconcile(event_for(a,"orderCancel"),db,r,enabled=True,scope=a)
        self.assertEqual(r.calls,[]);self.assertEqual(db.calls,[])
    def test_host_resolution_has_no_legacy_fallback(self):
        s=scope(2);db=Database()
        db.query=lambda sql:None
        self.assertIsNone(db.resolve_order_scope(s.connection_id,s.store_id))
        self.assertIsNone(db.resolve_delivery_scope(s.connection_id,s.store_id))
        db.query=lambda sql:dict(store_id=s.store_id,connection_id=s.connection_id,app_id=s.app_id,app_shop_id=s.app_shop_id,shop_id=s.shop_id)
        self.assertEqual(db.resolve_order_scope(s.connection_id,s.store_id),s)
        self.assertEqual(db.resolve_delivery_scope(s.connection_id,s.store_id),s)
