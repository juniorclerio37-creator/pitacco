"""External native acceptance recovery requires scoped official evidence."""
import unittest
from test_multishop_admission import scope,event
from test_project_order import fixture,ORDER
from native_recovery import recover
from project_order import request_id

class Inbox:
    def __init__(self,s):self.scope=s
    def reserve_native_recovery(self,rows,now,interval):return rows[0]
    def original_native_event(self,oid,kind):
        return event(self.scope) if kind=="orderNew" else None

class DB:
    def __init__(self,s):self.scope=s;self.calls=[]
    def partner_enabled(self):return True
    def native_candidates(self):return [{"oid":str(ORDER),"rid":request_id(ORDER,scope=self.scope),"number":"12"}]
    def admitted(self,oid,rid):return rid==request_id(oid,scope=self.scope)
    def reconcile_native_accept(self,*args):self.calls.append(args);return "advance"

class Reader:
    def __init__(self,s,statuses=(200,200),mode="platform"):
        self.scope=s;self.statuses=iter(statuses);self.mode=mode;self.calls=0
    def detail(self,oid):
        self.calls+=1
        d=fixture(self.mode)
        o=d["data"]["order_info"];o["shop"]={"shop_id":self.scope.shop_id,"app_shop_id":self.scope.app_shop_id}
        o["status"]=next(self.statuses)
        return d

class ExternalNativeAcceptTests(unittest.TestCase):
    def test_all_three_accounts_recover_preparation_without_delivery_event(self):
        for i in (1,2,3):
            for status in (200,400,500):
                s=scope(i);db=DB(s);reader=Reader(s,(status,status))
                self.assertEqual(recover(Inbox(s),db,reader,scope=s,clock=lambda:1797157695),{"status":"advance"})
                self.assertEqual(db.calls,[(str(ORDER),request_id(ORDER,scope=s),status,1797157695)])
                self.assertEqual(reader.calls,2)
    def test_changed_official_state_never_commits(self):
        s=scope(1);db=DB(s)
        self.assertEqual(recover(Inbox(s),db,Reader(s,(200,400)),scope=s,clock=lambda:1797157695),{"status":"review"})
        self.assertEqual(db.calls,[])
    def test_own_fleet_never_uses_native_recovery(self):
        s=scope(2);db=DB(s)
        self.assertEqual(recover(Inbox(s),db,Reader(s,mode="own"),scope=s,clock=lambda:1797157695),{"status":"review"})
        self.assertEqual(db.calls,[])
