import hashlib
import unittest
from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID
from test_verify_event import fixture as event_fixture, encoded
from test_project_order import fixture as detail_fixture, ORDER
from plan_event import plan_event
from provider_reader import ProductionReader, GET_ORDER, GET_STORE

class Reader:
    def __init__(self,status=400):
        self.calls=[]
        self.status=status
    def detail(self,oid):
        self.calls.append(oid)
        response=detail_fixture()
        response["data"]["order_info"]["status"]=self.status
        return response
    def store(self):
        return {"biz_status":2}

def row(kind="orderReady"):
    raw=encoded(event_fixture(type=kind))
    return {"app_id":APP_ID,"app_shop_id":APP_SHOP_ID,"shop_id":SHOP_ID,
            "event_type":kind,"order_id":str(ORDER),"payload":raw,
            "body_sha256":hashlib.sha256(raw).hexdigest()}

class PlanTest(unittest.TestCase):
    def test_ready_400_does_not_infer_departure(self):
        reader=Reader()
        p=plan_event(row(),reader)
        self.assertEqual(reader.calls,[str(ORDER)])
        self.assertEqual(p["projection"]["provider_status"],400)
        self.assertTrue(p["never_infer_courier_departure"])
        self.assertFalse(p["operational_write_allowed"])
    def test_terminal_requires_reconciliation(self):
        self.assertEqual(plan_event(row("orderCancel"),Reader(921))["disposition"],"terminal_review")
    def test_corrupt_payload_never_calls_provider(self):
        r=row()
        r["payload"]+=b" "
        reader=Reader()
        with self.assertRaises(ValueError):
            plan_event(r,reader)
        self.assertEqual(reader.calls,[])
    def test_reader_only_queries_exact_order_id(self):
        calls=[]
        reader=ProductionReader(lambda:"fixture-token",lambda p,q:calls.append((p,q)) or detail_fixture())
        reader.detail(ORDER)
        self.assertEqual(calls,[(GET_ORDER,{"auth_token":"fixture-token","order_id":str(ORDER)})])
    def test_store_scope_checked(self):
        reader=ProductionReader(lambda:"fixture-token",lambda p,q:{"data":{"shop_id":1,"app_shop_id":APP_SHOP_ID}})
        with self.assertRaises(ValueError):
            reader.store()
if __name__=="__main__":
    unittest.main()
