import copy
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
            self.assertEqual(cycle(db,reader,"payment",scope=s,now=lambda:1797157695),{"status":"reconciled"})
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
        self.assertEqual(cycle(db,Reader(s,d,changed),"payment",scope=s),{"status":"review"})
        self.assertEqual(db.submitted,[])
        with self.assertRaises(ValueError):cycle(db,Reader(s,detail(scope(2))),"payment",scope=s)
        self.assertEqual(db.submitted,[])
    def test_completed_partner_reconciles_coupon_and_no_estimated_total(self):
        s=scope(3);d=bind(platform_live_shape(),s);o=d["data"]["order_info"];o["status"]=600
        o["promotions"][0]["promo_discount"]=1495;o["promotions"][0]["shop_subside_price"]=1000
        o["promotions"].append({"promo_type":11,"promo_discount":500,"shop_subside_price":0})
        o["price"]["others_fees"]["coupon_discount"]=500
        db=DB(s)
        self.assertEqual(cycle(db,Reader(s,d,d),"reconciliation",scope=s),{"status":"reconciled"})
        p=db.submitted[0][1]
        self.assertEqual(p["base_cents"],997);self.assertEqual(p["gross_cents"],997)
        self.assertIsNone(p["customer_total_cents"]);self.assertIsNone(p["merchant_settlement_cents"])
        o["promotions"][-1]["promo_discount"]=501
        with self.assertRaises(ValueError):final_projection(d,str(ORDER),s)
    def test_missing_money_never_guessed(self):
        s=scope(1);d=detail(s);d["data"]["order_info"]["pay_time"]=0
        del d["data"]["order_info"]["price"]["customer_need_paying_money"]
        with self.assertRaises(ValueError):payment_projection(d,str(ORDER),s)
        d=bind(platform_live_shape(),s);d["data"]["order_info"]["status"]=600
        del d["data"]["order_info"]["price"]["store_charged_delivery_price"]
        with self.assertRaises(ValueError):final_projection(d,str(ORDER),s)
