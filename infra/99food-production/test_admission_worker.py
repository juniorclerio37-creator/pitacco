import unittest
import copy
import hashlib
from test_verify_event import fixture, encoded
from admission_worker import process_new_order
from test_pitacco_receipt import simple
from test_plan_event import row
from test_project_order import ORDER
from verify_event import APP_SHOP_ID

class Reader:
    def __init__(self,responses):
        self.responses=iter(responses)
        self.calls=0
    def detail(self,oid):
        self.calls+=1
        assert oid==str(ORDER)
        return next(self.responses)

class AdmissionWorkerTest(unittest.TestCase):
    def setUp(self):
        self.row=row("orderNew")
        self.row["provider_timestamp"]=1797157691
        self.calls=[]
        self.now=lambda:1797157695
    def admit(self,*args):
        self.calls.append(args)
        return {"status":"admitted"}
    def run_worker(self,reader,enabled=True):
        return process_new_order(self.row,reader,self.admit,enabled=enabled,now=self.now)
    def paid_promoted(self,free_freight=False):
        response=simple(True)
        o=response["data"]["order_info"]
        o["pay_channel"]=260 if free_freight else 212
        o["promotions"]=[{"promo_type":2,"promo_discount":900,"shop_subside_price":900}]
        if free_freight:o["promotions"].append({"promo_type":3,"promo_discount":300,"shop_subside_price":300})
        freight=0 if free_freight else 300
        total=2100+freight+150
        o["price"].update(items_discount=900,delivery_discount=300 if free_freight else 0,delivery_price=freight,store_charged_delivery_price=300,real_price=total,real_pay_price=total,customer_need_paying_money=total)
        o["price"]["others_fees"]["coupon_discount"]=1200 if free_freight else 900
        e=fixture(type="orderNew",data=response["data"],timestamp=self.row["provider_timestamp"])
        raw=encoded(e)
        self.row.update(payload=raw,body_sha256=hashlib.sha256(raw).hexdigest())
        return response

    def test_paid_promotion_imports_without_customer_collection(self):
        for free in (False,True):
            r=self.paid_promoted(free)
            self.assertEqual(self.run_worker(Reader([r,r]))["status"],"admitted")
            receipt=self.calls[-1][4]
            self.assertEqual(receipt["discount"],9)
            self.assertEqual(receipt["delivery_fee_customer"],0 if free else 3)
            self.assertEqual(receipt["amount_to_collect"],0)
            self.assertTrue(receipt["provider_paid_own_verified"])
            self.assertEqual(receipt["payment_status"],"paid")

    def test_accepted_paid_order_recovered_from_original(self):
        r=self.paid_promoted()
        r["data"]["order_info"]["status"]=200
        self.now=lambda:1797158691
        self.assertEqual(process_new_order(self.row,Reader([r,r]),self.admit,enabled=True,now=self.now,recover_accepted=True)["status"],"admitted")
        self.assertEqual(self.calls[-1][4]["provider_status"],200)
        self.assertEqual(self.calls[-1][4]["provider_recovery_observed_epoch"],1797158691)

    def test_offline_promotion_cash_and_card(self):
        for channel in (153,154,262,263,264):
            for free in (False,True):
                r=self.paid_promoted(free)
                o=r["data"]["order_info"]
                o.update(pay_method=2,pay_channel=channel,pay_time=0,change_for=5000 if channel==153 else 0)
                e=fixture(type="orderNew",data=r["data"],timestamp=self.row["provider_timestamp"])
                raw=encoded(e)
                self.row.update(payload=raw,body_sha256=hashlib.sha256(raw).hexdigest())
                self.assertEqual(self.run_worker(Reader([r,r]))["status"],"admitted")
                receipt=self.calls[-1][4]
                self.assertEqual(receipt["amount_to_collect"],22.5 if free else 25.5)
                self.assertEqual(receipt["payment_status"],"pending")
                self.assertEqual(receipt["payment"],"CASH" if channel==153 else "card_on_delivery")
                self.assertTrue(receipt["collect_on_delivery"])
                self.assertEqual(receipt["change_for"] if channel==153 else receipt.get("change_for"),50 if channel==153 else None)

    def test_paid_conflicting_evidence_not_admitted(self):
        r=self.paid_promoted()
        r["data"]["order_info"]["price"]["customer_need_paying_money"]=1
        self.assertEqual(self.run_worker(Reader([r]))["status"],"review")
        self.assertEqual(self.calls,[])

    def test_default_disabled(self):
        reader=Reader([])
        self.assertEqual(self.run_worker(reader,False),{"status":"disabled"})
        self.assertEqual(reader.calls,0)
        self.assertEqual(self.calls,[])
    def test_fresh_detail_and_exact_admission(self):
        reader=Reader([simple(),simple()])
        self.assertEqual(self.run_worker(reader),{"status":"admitted"})
        self.assertEqual(reader.calls,2)
        self.assertEqual(len(self.calls),1)
        self.assertEqual(self.calls[0][0],APP_SHOP_ID)
        self.assertEqual(self.calls[0][4]["amount_to_collect"],34.5)
    def test_changed_detail_never_admits(self):
        changed=simple()
        changed["data"]["order_info"]["status"]=200
        self.assertEqual(self.run_worker(Reader([simple(),changed]))["status"],"review")
        self.assertEqual(self.calls,[])
    def test_old_event_never_queries(self):
        self.now=lambda:1797158000
        reader=Reader([])
        self.assertEqual(self.run_worker(reader),{"status":"expired"})
        self.assertEqual(reader.calls,0)
    def test_already_accepted_never_admits(self):
        accepted=simple()
        accepted["data"]["order_info"]["status"]=200
        self.assertEqual(self.run_worker(Reader([accepted]))["status"],"review")
        self.assertEqual(self.calls,[])

if __name__=="__main__":
    unittest.main()
