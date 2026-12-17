import copy
import hashlib
import json
import unittest
from test_multishop_admission import scope, detail
from test_platform_financial import platform_live_shape
from test_project_order import ORDER
from project_order import request_id
from scoped_finance_worker import cycle,payment_projection,final_projection

def bind(d,s):
    d["data"]["order_info"]["shop"]={"shop_id":s.shop_id,"app_shop_id":s.app_shop_id}
    return d

class DB:
    def __init__(self,s):
        self.scope=s;self.submitted=[]
        self.claim={"status":"claimed","admission":{"connection_id":s.connection_id,"store_id":s.store_id,
            "provider_order_id":str(ORDER),"request_id":request_id(ORDER,scope=s),"event_digest":"a"*64}}
    def claim_finance(self,lane):return self.claim
    def submit_finance(self,lane,p):
        self.submitted.append((lane,p));return {"status":"verified"}

def original_for(db,s,response):
    data=copy.deepcopy(response["data"])
    data["order_id"]=ORDER
    data["order_info"]["status"]=100
    raw=json.dumps({"type":"orderNew","timestamp":1797157691,"app_id":s.app_id,
                    "app_shop_id":s.app_shop_id,"data":data}).encode()
    digest=hashlib.sha256(raw).hexdigest()
    db.claim["admission"]["event_digest"]=digest
    row=dict(app_id=s.app_id,app_shop_id=s.app_shop_id,shop_id=s.shop_id,
             event_type="orderNew",order_id=str(ORDER),provider_timestamp=1797157691,
             payload=raw,body_sha256=digest)
    return lambda oid,dg: row if (oid,dg)==(str(ORDER),digest) else None

class Reader:
    def __init__(self,s,*responses):self.scope=s;self.responses=list(responses);self.calls=[]
    def detail(self,oid):
        self.calls.append(oid);return copy.deepcopy(self.responses.pop(0))

class ScopedFinanceTest(unittest.TestCase):
    def test_three_accounts_separate_cash_evidence(self):
        ids=[]
        for i in (1,2,3):
            s=scope(i);d=detail(s);d["data"]["order_info"]["pay_time"]=0
            d["data"]["order_info"]["change_for"]=5000
            d["data"]["order_info"]["price"].pop("order_price")
            db=DB(s);reader=Reader(s,d,d)
            self.assertEqual(cycle(db,reader,"payment",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695),{"status":"reconciled"})
            p=db.submitted[0][1];ids.append(p["request_id"])
            self.assertEqual(p["payment_patch"]["amount_to_collect"],34.5)
            self.assertEqual(p["payment_patch"]["change_for"],50)
            self.assertEqual(len(reader.calls),2)
        self.assertEqual(len(set(ids)),3)
    def test_online_and_partner_offline_never_charge_own_courier(self):
        s=scope(2);d=bind(platform_live_shape(),s);o=d["data"]["order_info"]
        o.update(status=200,pay_time=1797157691);o["price"]["shop_paid_money"]=0
        p=payment_projection(d,str(ORDER),s)["payment_patch"]
        self.assertEqual(p["amount_to_collect"],0);self.assertEqual(p["payment_status"],"paid")
        o.update(pay_method=2,pay_channel=153,pay_time=0);o["price"]["shop_paid_money"]=1200
        p=payment_projection(d,str(ORDER),s)["payment_patch"]
        self.assertEqual(p["provider_platform_store_collection"],12)
        self.assertEqual(p["amount_to_collect"],0);self.assertFalse(p["collect_on_delivery"])
    def test_wrong_claim_and_changed_detail_do_not_submit(self):
        s=scope(1);d=detail(s);d["data"]["order_info"]["pay_time"]=0
        db=DB(s);db.claim["admission"]["connection_id"]=scope(2).connection_id
        reader=Reader(s,d,d)
        with self.assertRaises(ValueError):cycle(db,reader,"payment",scope=s)
        self.assertEqual(reader.calls,[])
        db=DB(s);changed=copy.deepcopy(d);changed["data"]["order_info"]["price"]["customer_need_paying_money"]=9999
        with self.assertRaises(ValueError):cycle(db,Reader(s,d,changed),"payment",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695)
        self.assertEqual(db.submitted,[])
        with self.assertRaises(ValueError):cycle(db,Reader(s,detail(scope(2)),detail(scope(2))),"payment",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695)
        self.assertEqual(db.submitted,[])
    def test_completed_partner_reconciles_coupon_and_no_estimated_total(self):
        s=scope(3);d=bind(platform_live_shape(),s);o=d["data"]["order_info"];o["status"]=600;o["pay_time"]=1797157691
        o["promotions"][0]["promo_discount"]=1495;o["promotions"][0]["shop_subside_price"]=1000
        o["promotions"].append({"promo_type":11,"promo_discount":500,"shop_subside_price":0})
        o["price"]["others_fees"]["coupon_discount"]=500
        db=DB(s)
        self.assertEqual(cycle(db,Reader(s,d,d),"reconciliation",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695),{"status":"reconciled"})
        p=db.submitted[0][1]
        self.assertEqual(p["base_cents"],997);self.assertEqual(p["gross_cents"],997)
        self.assertIsNone(p["customer_total_cents"]);self.assertIsNone(p["merchant_settlement_cents"])
        o["promotions"][-1]["promo_discount"]=501
        with self.assertRaises(ValueError):final_projection(d,str(ORDER),s)
    def test_missing_original_and_original_conflict_block_payment(self):
        s=scope(1);d=detail(s);d["data"]["order_info"]["pay_time"]=0
        db=DB(s);reader=Reader(s,d,d)
        self.assertEqual(cycle(db,reader,"payment",scope=s,load_original=lambda *_:None),{"status":"review"})
        self.assertEqual(reader.calls,[]);self.assertEqual(db.submitted,[])
        changed=copy.deepcopy(d);changed["data"]["order_info"]["price"]["customer_need_paying_money"]=9999
        with self.assertRaises(ValueError):
            cycle(db,Reader(s,changed,changed),"payment",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695)
        self.assertEqual(db.submitted,[])
    def test_prepaid_own_total_never_becomes_collection(self):
        from test_pitacco_receipt import simple
        s=scope(2);d=bind(simple(True),s)
        price=d["data"]["order_info"]["price"];price["customer_need_paying_money"]=price["real_pay_price"]
        db=DB(s)
        self.assertEqual(cycle(db,Reader(s,d,d),"payment",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695),{"status":"reconciled"})
        patch=db.submitted[0][1]["payment_patch"]
        self.assertEqual(patch["payment_status"],"paid")
        self.assertEqual(patch["amount_to_collect"],0)
        self.assertFalse(patch["collect_on_delivery"])
    def test_final_original_amount_conflict_and_missing_original(self):
        s=scope(3);d=bind(platform_live_shape(),s)
        d["data"]["order_info"]["status"]=600
        db=DB(s);reader=Reader(s,d,d)
        self.assertEqual(cycle(db,reader,"reconciliation",scope=s,load_original=lambda *_:None),{"status":"review"})
        self.assertEqual(reader.calls,[])
        changed=copy.deepcopy(d)
        changed["data"]["order_info"]["price"]["store_charged_delivery_price"]=599
        with self.assertRaises(ValueError):
            cycle(db,Reader(s,changed,changed),"reconciliation",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695)
        self.assertEqual(db.submitted,[])
    def test_final_original_identity_and_account_conflict(self):
        s=scope(2);d=bind(platform_live_shape(),s)
        d["data"]["order_info"]["status"]=600
        db=DB(s)
        changed=copy.deepcopy(d)
        changed["data"]["order_info"]["order_items"][0]["name"]="Different product"
        with self.assertRaises(ValueError):
            cycle(db,Reader(s,changed,changed),"reconciliation",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695)
        self.assertEqual(db.submitted,[])
    def test_missing_money_never_guessed(self):
        s=scope(1);d=detail(s);d["data"]["order_info"]["pay_time"]=0
        del d["data"]["order_info"]["price"]["customer_need_paying_money"]
        with self.assertRaises(ValueError):payment_projection(d,str(ORDER),s)
        d=bind(platform_live_shape(),s);d["data"]["order_info"]["status"]=600
        del d["data"]["order_info"]["price"]["store_charged_delivery_price"]
        with self.assertRaises(ValueError):final_projection(d,str(ORDER),s)



    def test_own_completed_promotions_and_sparse_financial_data_all_accounts(self):
        for i in (1,2,3):
            s=scope(i);d=detail(s);o=d["data"]["order_info"]
            o.update(status=600,pay_time=0)
            o["promotions"]=[{"promo_type":2,"promo_discount":500,"shop_subside_price":200}]
            o["price"].update(items_discount=500,real_price=2950,real_pay_price=2950,customer_need_paying_money=2950)
            o["price"]["others_fees"]["coupon_discount"]=500
            db=DB(s)
            self.assertEqual(cycle(db,Reader(s,d,d),"reconciliation",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695),{"status":"reconciled"})
            p=db.submitted[0][1]
            self.assertEqual(p["gross_cents"],2950)
            self.assertEqual(p["base_cents"],2500)
            # Primary final accounting does not require promotion metadata.
            del o["promotions"]
            db=DB(s)
            self.assertEqual(cycle(db,Reader(s,d,d),"reconciliation",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695),{"status":"reconciled"})

    def test_final_original_item_price_conflict(self):
        s=scope(1);d=detail(s);o=d["data"]["order_info"];o.update(status=600,pay_time=0)
        db=DB(s);original=original_for(db,s,d)
        changed=copy.deepcopy(d);changed["data"]["order_info"]["order_items"][0]["sku_price"]+=1
        with self.assertRaisesRegex(ValueError,"final_original_item_amount_conflict"):
            cycle(db,Reader(s,changed,changed),"reconciliation",scope=s,load_original=original,now=lambda:1797157695)
        self.assertEqual(db.submitted,[])

    def test_final_partner_online_requires_original_payment_timestamp(self):
        s=scope(2);d=bind(platform_live_shape(),s);o=d["data"]["order_info"];o["status"]=600
        db=DB(s);o.pop("pay_time",None)
        with self.assertRaisesRegex(ValueError,"final_payment_time"):
            cycle(db,Reader(s,d,d),"reconciliation",scope=s,load_original=original_for(db,s,d),now=lambda:1797157695)
        self.assertEqual(db.submitted,[])
        o["pay_time"]=1797157691;db=DB(s);original=original_for(db,s,d)
        del o["pay_time"]
        self.assertEqual(cycle(db,Reader(s,d,d),"reconciliation",scope=s,load_original=original,now=lambda:1797157695),{"status":"reconciled"})
