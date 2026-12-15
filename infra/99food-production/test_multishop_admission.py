import copy
import hashlib
import json
import unittest
from shop_scope import ShopScope, LEGACY_SCOPE
from project_order import project, request_id
from provider_reader import ProductionReader, GET_ORDER, GET_STORE
from admission_worker import process_new_order
from test_pitacco_receipt import simple
from test_project_order import ORDER

def scope(i):
    return ShopScope("00000000-0000-4000-8000-000000000001",LEGACY_SCOPE.app_id,
                     f"fixture-binding-{i}",str(9000000000000000000+i),
                     f"10000000-0000-4000-8000-{i:012d}")

def detail(s):
    d=simple()
    d["data"]["order_info"]["shop"]={"shop_id":s.shop_id,"app_shop_id":s.app_shop_id}
    return d

def event(s):
    raw=json.dumps({"type":"orderNew","timestamp":1797157691,"app_id":s.app_id,
        "app_shop_id":s.app_shop_id,"data":{"order_id":str(ORDER)}}).encode()
    return {"app_id":s.app_id,"app_shop_id":s.app_shop_id,"shop_id":s.shop_id,
        "event_type":"orderNew","order_id":str(ORDER),"provider_timestamp":1797157691,
        "payload":raw,"body_sha256":hashlib.sha256(raw).hexdigest()}

class MultiShopAdmissionTest(unittest.TestCase):
    def test_distinct_accounts_same_external_order_id(self):
        receipts=[]; requests=[]; tokens=[]
        for i in (1,2,3):
            s=scope(i)
            def fetch(path,params):
                self.assertEqual(path,GET_ORDER)
                tokens.append(params["auth_token"])
                return detail(s)
            reader=ProductionReader(lambda:f"synthetic-token-{i}",fetch=fetch,scope=s)
            def admit(store,request,digest,ts,receipt):
                self.assertEqual(store,s.store_id)
                self.assertEqual(receipt["provider_shop_id"],s.shop_id)
                self.assertEqual(receipt["provider_app_shop_id"],s.app_shop_id)
                receipts.append(receipt);requests.append(request)
                return {"status":"admitted"}
            self.assertEqual(process_new_order(event(s),reader,admit,enabled=True,
                now=lambda:1797157695,scope=s),{"status":"admitted"})
        self.assertEqual(len(set(requests)),3)
        self.assertEqual(tokens,["synthetic-token-1"]*2+["synthetic-token-2"]*2+["synthetic-token-3"]*2)
        self.assertTrue(all(r["amount_to_collect"]==34.5 for r in receipts))

    def test_wrong_reader_event_or_detail_never_admits(self):
        a,b=scope(1),scope(2)
        reader=ProductionReader(lambda:"synthetic",fetch=lambda *_:detail(b),scope=a)
        fail=lambda *args:self.fail("unexpected admission")
        for row,binding in ((event(b),a),(event(a),b),(event(a),a)):
            with self.assertRaises(ValueError):
                process_new_order(row,reader,fail,enabled=True,now=lambda:1797157695,scope=binding)

    def test_legacy_request_unchanged_and_store_identity_separate(self):
        a,b=scope(1),scope(2)
        self.assertEqual(request_id(ORDER),request_id(ORDER,scope=LEGACY_SCOPE))
        self.assertNotEqual(request_id(ORDER,scope=a),request_id(ORDER,scope=b))
        self.assertEqual(project(detail(a),ORDER,scope=a)["request_id"],request_id(ORDER,scope=a))
        self.assertNotEqual(a.store_id,a.app_shop_id)

    def test_store_token_checked_against_exact_shop(self):
        a,b=scope(1),scope(2)
        reader=ProductionReader(lambda:"synthetic",fetch=lambda *_:{"data":{"shop_id":b.shop_id,"app_shop_id":b.app_shop_id}},scope=a)
        with self.assertRaises(ValueError):reader.store()
