import unittest
from test_multishop_admission import scope
from test_multishop_actions import scoped_detail,scoped_local
from test_order_actions import Adapter
from test_project_order import ORDER
from project_order import request_id,project
from order_actions import execute
from scoped_lifecycle_projection import project_admitted_lifecycle

def sparse(s,status):
    d=scoped_detail(s,status)
    info=d["data"]["order_info"]
    # The missing accounting information must not be fabricated.
    for node in (d["data"],info):
        node.pop("price",None)
    return d

def binding(s):
    return dict(connection_id=s.connection_id,store_id=s.store_id,mode="loja",number="12")

class ScopedLifecycleTests(unittest.TestCase):
    def test_sparse_requires_exact_durable_binding(self):
        for i in (1,2,3):
            s=scope(i);d=sparse(s,200)
            with self.assertRaises(ValueError):project(d,ORDER,scope=s)
            calls=[]
            def lookup(oid,rid):
                calls.append((oid,rid));return binding(s)
            p=project_admitted_lifecycle(d,ORDER,scope=s,lookup=lookup)
            self.assertEqual(p["provider_status"],200)
            self.assertFalse(p["operational_write_allowed"])
            self.assertNotIn("price_cents",p)
            self.assertEqual(calls,[(str(ORDER),request_id(ORDER,scope=s))])
            for wrong in (None,binding(scope(1 if i!=1 else 2)),dict(binding(s),number="13")):
                with self.assertRaises(ValueError):
                    project_admitted_lifecycle(d,ORDER,scope=s,lookup=lambda *_:wrong)
    def test_sparse_preparation_preserves_exact_scope(self):
        for i in (1,2,3):
            s=scope(i);a=Adapter([sparse(s,100),sparse(s,200)])
            a.scope=s
            a.lifecycle=lambda response,oid:project_admitted_lifecycle(response,oid,scope=s,lookup=lambda *_:binding(s))
            self.assertEqual(execute(scoped_local(s,100),"confirm",a,enabled=True,scope=s)["status"],"confirmed")
    def test_invalid_shop_never_reaches_lookup(self):
        s=scope(1)
        with self.assertRaises(ValueError):
            project_admitted_lifecycle(sparse(scope(2),200),ORDER,scope=s,lookup=lambda *_:self.fail("wrong shop"))


    def test_sparse_own_fleet_operations_and_pin(self):
        from test_own_delivery_executor import Adapter as OwnAdapter
        from test_own_delivery_plan import DID,CID,NOW
        from own_delivery_executor import execute_own_delivery
        for i in (1,2,3):
            s=scope(i)
            for action,before,after in (("dispatch",200,400),("track",400,400),("verify_code",500,600)):
                a=OwnAdapter(before,after);a.scope=s
                o=scoped_local(s,before);o.update(id=a.state["order"]["id"],preparation_status="ready")
                a.state["order"]=o
                for k in ("delivery","courier"):a.state[k]["store_id"]=s.store_id
                a.responses=[sparse(s,before),sparse(s,after)]
                a.lifecycle=lambda response,oid:project_admitted_lifecycle(response,oid,scope=s,lookup=lambda *_:binding(s))
                result=execute_own_delivery(DID,CID,action,a,enabled=True,scope=s,clock=lambda:NOW,code="0123" if action=="verify_code" else None)
                self.assertEqual(result["status"],"acknowledged" if action=="track" else "confirmed")
                self.assertEqual(a.calls.count("post"),1)
                self.assertNotIn("0123",str(a.calls))
    def test_sparse_pin_recovery_requires_matching_ledger(self):
        from test_own_delivery_executor import Adapter as OwnAdapter,RID
        from test_own_delivery_plan import DID,CID,NOW
        from own_delivery_executor import recover_own_delivery
        s=scope(2)
        for valid in (False,True):
            a=OwnAdapter(500,600);a.scope=s;a.responses=[sparse(s,600)]
            a.recovery_context=lambda *_:dict(id=RID,action="verify_code",state="acknowledged",provider_errno=0,delivery_id=DID,actor_id=CID,external_order_id=str(ORDER),connection_id=s.connection_id,store_id=s.store_id)
            a.lifecycle=lambda response,oid:project_admitted_lifecycle(response,oid,scope=s,lookup=lambda *_:binding(s) if valid else binding(scope(3)))
            self.assertEqual(recover_own_delivery(DID,CID,a,enabled=True,clock=lambda:NOW,scope=s)["status"],"confirmed" if valid else "review")
            self.assertNotIn("post",a.calls)
            self.assertEqual("commit" in a.calls,valid)
