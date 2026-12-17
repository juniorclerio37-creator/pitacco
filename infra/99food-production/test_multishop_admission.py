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

class MultiShopNativeAdmissionTest(unittest.TestCase):
    @staticmethod
    def pair_for(s):
        from test_platform_receipt import pair
        d,e=pair()
        binding={"shop_id":s.shop_id,"app_shop_id":s.app_shop_id}
        d["data"]["order_info"]["shop"]=dict(binding)
        e["data"]["order_info"]["shop"]=dict(binding)
        e["app_id"]=int(s.app_id)
        e["app_shop_id"]=s.app_shop_id
        raw=json.dumps(e).encode()
        row={"app_id":s.app_id,"app_shop_id":s.app_shop_id,"shop_id":s.shop_id,
             "event_type":"orderNew","order_id":str(ORDER),"provider_timestamp":e["timestamp"],
             "payload":raw,"body_sha256":hashlib.sha256(raw).hexdigest()}
        return d,row

    def test_all_three_partner_accounts_reconcile_same_financial_shape(self):
        from platform_financial import native_financial_preview
        calls=[]
        for i in (1,2,3):
            s=scope(i);d,row=self.pair_for(s)
            preview=native_financial_preview(d,ORDER,scope=s)
            self.assertEqual(preview["merchant_rule_basis_cents"],997)
            self.assertIsNone(preview["customer_total_cents"])
            reader=ProductionReader(lambda:f"token-{i}",fetch=lambda *_:copy.deepcopy(d),scope=s)
            def admit(store,request,digest,ts,r):
                self.assertEqual(store,s.store_id)
                self.assertEqual(request,request_id(ORDER,scope=s))
                self.assertEqual(r["provider_shop_id"],s.shop_id)
                self.assertEqual(r["provider_app_shop_id"],s.app_shop_id)
                self.assertEqual(r["provider_merchant_rule_basis"],9.97)
                self.assertEqual(r["amount_to_collect"],0)
                self.assertFalse(r["collect_on_delivery"])
                self.assertNotIn("provider_dispatch",r)
                calls.append(request)
                return {"status":"admitted"}
            self.assertEqual(process_new_order(row,reader,admit,enabled=True,
                now=lambda:1797157695,scope=s),{"status":"admitted"})
        self.assertEqual(len(set(calls)),3)

    def test_native_financial_and_receipt_reject_wrong_account(self):
        from platform_financial import native_financial_preview
        from platform_receipt import prepare_platform_receipt
        a,b=scope(1),scope(2)
        d,row=self.pair_for(a)
        with self.assertRaises(ValueError):
            native_financial_preview(d,ORDER,scope=b)
        with self.assertRaises(ValueError):
            prepare_platform_receipt(d,ORDER,row["payload"],scope=b)
        reader=ProductionReader(lambda:"synthetic",fetch=lambda *_:d,scope=b)
        with self.assertRaises(ValueError):
            process_new_order(row,reader,lambda *_:self.fail("cross-account admission"),
                              enabled=True,now=lambda:1797157695,scope=b)

class LiveFinancialParityTests(unittest.TestCase):
    def original(self,s,d):
        row=event(s);e=json.loads(row["payload"])
        e["data"]=copy.deepcopy(d["data"])
        e["data"]["order_info"]["status"]=100
        e["data"]["order_id"]=ORDER
        raw=json.dumps(e).encode()
        row.update(payload=raw,body_sha256=hashlib.sha256(raw).hexdigest())
        return row

    def test_own_promotion_and_recovery_all_accounts(self):
        for i in (1,2,3):
            s=scope(i);d=detail(s);o=d["data"]["order_info"]
            o["promotions"]=[{"promo_type":2,"promo_discount":500,"shop_subside_price":200}]
            o["price"].update(items_discount=500,real_price=2950,real_pay_price=2950,customer_need_paying_money=2950)
            o["price"]["others_fees"]["coupon_discount"]=500
            row=self.original(s,d)
            reader=ProductionReader(lambda:"synthetic",fetch=lambda *_:copy.deepcopy(d),scope=s)
            def admit(store,req,digest,ts,r):
                self.assertEqual(req,request_id(ORDER,scope=s))
                self.assertTrue(r["provider_verified_own"])
                self.assertEqual(r["discount"],5)
                self.assertEqual(r["amount_to_collect"],29.5)
                self.assertEqual(r["provider_status"],200)
                self.assertEqual(r["provider_recovery_observed_epoch"],1797158500)
                return {"status":"admitted"}
            o["status"]=200
            self.assertEqual(process_new_order(row,reader,admit,enabled=True,scope=s,recover_accepted=True,now=lambda:1797158500)["status"],"admitted")
            self.assertEqual(process_new_order(row,reader,lambda *_:self.fail("stale accepted without recovery"),enabled=True,scope=s,now=lambda:1797158500)["status"],"expired")
            o["status"]=100
            self.assertEqual(process_new_order(row,reader,lambda *_:self.fail("stale new imported"),enabled=True,scope=s,recover_accepted=True,now=lambda:1797158500)["status"],"expired")

    def test_partner_offline_never_charges_own_courier(self):
        for i in (1,2,3):
            s=scope(i);d,row=MultiShopNativeAdmissionTest.pair_for(s)
            e=json.loads(row["payload"])
            for data in (d["data"],e["data"]):
                o=data["order_info"];o.update(pay_method=2,pay_channel=153,pay_time=0)
                o["price"]["shop_paid_money"]=2000
            raw=json.dumps(e).encode();row.update(payload=raw,body_sha256=hashlib.sha256(raw).hexdigest())
            reader=ProductionReader(lambda:"synthetic",fetch=lambda *_:copy.deepcopy(d),scope=s)
            def admit(store,req,digest,ts,r):
                self.assertEqual(r["provider_platform_store_collection"],20)
                self.assertTrue(r["provider_platform_payment_on_delivery"])
                self.assertEqual(r["amount_to_collect"],0)
                self.assertFalse(r["collect_on_delivery"])
                self.assertTrue(r["provider_verified_platform"])
                return {"status":"admitted"}
            self.assertEqual(process_new_order(row,reader,admit,enabled=True,scope=s,now=lambda:1797157695)["status"],"admitted")

    def test_signed_financial_omission_recovery_all_accounts(self):
        from scoped_financial_omission import complete_missing_finance
        for i in (1,2,3):
            s=scope(i);d=detail(s);o=d["data"]["order_info"]
            o["promotions"]=[{"promo_type":2,"promo_discount":500,"shop_subside_price":200}]
            o["price"].update(items_discount=500,real_price=2950,real_pay_price=2950,customer_need_paying_money=2950)
            o["price"]["others_fees"]["coupon_discount"]=500
            row=self.original(s,d)
            o["price"].pop("real_pay_price")
            before=copy.deepcopy(d)
            restored=complete_missing_finance(row,d,now=1797157695,scope=s)
            self.assertEqual(restored["data"]["order_info"]["price"]["real_pay_price"],2950)
            self.assertEqual(d,before)
            reader=ProductionReader(lambda:"synthetic",fetch=lambda *_:copy.deepcopy(d),scope=s)
            def admit(store,req,digest,ts,r):
                self.assertTrue(r["provider_verified_own"])
                self.assertEqual(r["amount_to_collect"],29.5)
                return {"status":"admitted"}
            self.assertEqual(process_new_order(row,reader,admit,enabled=True,scope=s,now=lambda:1797157695)["status"],"admitted")
            o["price"]["real_pay_price"]=2951
            restored=complete_missing_finance(row,d,now=1797157695,scope=s)
            self.assertEqual(restored["data"]["order_info"]["price"]["real_pay_price"],2951)
            self.assertEqual(process_new_order(row,reader,lambda *_:self.fail("conflicting amount admitted"),enabled=True,scope=s,now=lambda:1797157695)["status"],"review")
            with self.assertRaises(ValueError):
                complete_missing_finance(row,d,now=1797157695,scope=scope(i+1))
