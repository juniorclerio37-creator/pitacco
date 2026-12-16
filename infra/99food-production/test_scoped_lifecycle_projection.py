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
