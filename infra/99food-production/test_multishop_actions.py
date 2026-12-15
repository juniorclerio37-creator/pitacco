import unittest
from test_multishop_admission import scope
from test_order_actions import Adapter as ActionAdapter, local, detail
from test_own_delivery_executor import Adapter as OwnAdapter
from test_own_delivery_plan import DID,CID,NOW
from test_project_order import ORDER
from project_order import request_id
from order_actions import execute
from own_delivery_executor import execute_own_delivery

def scoped_detail(s,status):
    d=detail(status)
    d["data"]["order_info"]["shop"]={"shop_id":s.shop_id,"app_shop_id":s.app_shop_id}
    return d

def scoped_local(s,status):
    o=local(status);o.update(store_id=s.store_id,request_id=request_id(ORDER,scope=s))
    o["receipt"].update(provider_app_id=s.app_id,provider_app_shop_id=s.app_shop_id,provider_shop_id=s.shop_id,marketplace_connection_id=s.connection_id)
    return o

class ScopedActionsTest(unittest.TestCase):
    def test_confirm_ready_cancel_each_account(self):
        for s in (scope(1),scope(2),scope(3)):
            for action,before,after in (("confirm",100,200),("ready",200,400),("cancel",200,921)):
                a=ActionAdapter([scoped_detail(s,before),scoped_detail(s,after)]);a.scope=s
                result=execute(scoped_local(s,before),action,a,enabled=True,scope=s,reason_id=1010 if action=="cancel" else None)
                self.assertEqual(result["status"],"confirmed")
    def test_cross_scope_never_posts(self):
        a,b=scope(1),scope(2)
        adapter=ActionAdapter([]);adapter.scope=a
        with self.assertRaises(ValueError):execute(scoped_local(b,100),"confirm",adapter,enabled=True,scope=a)
        with self.assertRaises(ValueError):execute(scoped_local(b,100),"confirm",adapter,enabled=True,scope=b)
        self.assertEqual(adapter.calls,[])
    def test_shared_courier_dispatch_track_and_pin(self):
        for s in (scope(1),scope(2),scope(3)):
            for action,before,after in (("dispatch",200,400),("track",400,400),("verify_code",500,600)):
                a=OwnAdapter(before,after);a.scope=s
                o=scoped_local(s,before);o.update(id=a.state["order"]["id"],preparation_status="ready")
                a.state["order"]=o
                for k in ("delivery","courier"):a.state[k]["store_id"]=s.store_id
                a.responses=[scoped_detail(s,before),scoped_detail(s,after)]
                result=execute_own_delivery(DID,CID,action,a,enabled=True,scope=s,clock=lambda:NOW,code="0123" if action=="verify_code" else None)
                self.assertEqual(result["status"],"acknowledged" if action=="track" else "confirmed")
                self.assertEqual(a.calls.count("post"),1)
                self.assertNotIn("0123",str(a.calls))
    def test_wrong_connection_before_provider_read(self):
        a,b=scope(1),scope(2)
        adapter=OwnAdapter();adapter.scope=a
        adapter.state["order"]["receipt"]["marketplace_connection_id"]=b.connection_id
        self.assertEqual(execute_own_delivery(DID,CID,"dispatch",adapter,enabled=True,scope=a,clock=lambda:NOW),{"status":"blocked"})
        self.assertEqual(adapter.calls,[])
