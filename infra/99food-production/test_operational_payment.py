import copy
import unittest
from operational_payment import operational_payment
from test_project_order import fixture,ORDER
from test_operational_admission import make_row,NOW
from project_order import request_id
from verify_event import APP_SHOP_ID

def sample(mode="own",method=2,channel=153):
    f=fixture(mode,method,channel)
    f["data"]["order_info"]["pay_time"]=NOW-30 if method==1 else 0
    row=make_row(f)
    a={"store_id":APP_SHOP_ID,"provider_order_id":str(ORDER),"request_id":request_id(ORDER),
       "event_digest":row["body_sha256"]}
    return f,row,a

class OperationalPaymentTests(unittest.TestCase):
    def test_independent_of_promotions_and_other_fees(self):
        f,_,_=sample();i=f["data"]["order_info"]
        i["promotions"]=[{"promo_type":999}];i["price"]["others_fees"]="unavailable"
        row=make_row(f);a={"store_id":APP_SHOP_ID,"provider_order_id":str(ORDER),"request_id":request_id(ORDER),"event_digest":row["body_sha256"]}
        p=operational_payment(a,row,f,f,now=NOW)
        self.assertEqual(p["payment_patch"]["amount_to_collect"],30.50)
        self.assertFalse(p["accounting_authorized"])
    def test_platform_does_not_collect_from_customer(self):
        f,r,a=sample("platform")
        p=operational_payment(a,r,f,f,now=NOW)["payment_patch"]
        self.assertEqual(p["amount_to_collect"],0)
        self.assertEqual(p["provider_platform_store_collection"],20)
        self.assertFalse(p["collect_on_delivery"])
    def test_online_duplicate_total_not_collected(self):
        f,_,_=sample("own",1,212);p=f["data"]["order_info"]["price"]
        p["customer_need_paying_money"]=p["real_pay_price"]
        r=make_row(f);a={"store_id":APP_SHOP_ID,"provider_order_id":str(ORDER),"request_id":request_id(ORDER),"event_digest":r["body_sha256"]}
        self.assertEqual(operational_payment(a,r,f,f,now=NOW)["payment_patch"]["amount_to_collect"],0)
    def test_unknown_or_conflicting_collection_is_rejected(self):
        f,r,a=sample()
        for v in (None,0,99):
            g=copy.deepcopy(f);g["data"]["order_info"]["price"]["customer_need_paying_money"]=v
            with self.assertRaises(ValueError):operational_payment(a,r,g,g,now=NOW)
    def test_later_delivery_state_can_validate_but_terminal_cannot(self):
        f,r,a=sample()
        for status in (400,500):
            f["data"]["order_info"]["status"]=status
            self.assertEqual(operational_payment(a,r,f,f,now=NOW)["provider_status"],status)
        f["data"]["order_info"]["status"]=600
        with self.assertRaises(ValueError):operational_payment(a,r,f,f,now=NOW)
    def test_cash_change_preserved_only_when_verified(self):
        f,_,_=sample();f["data"]["order_info"]["change_for"]=5000
        r=make_row(f);a={"store_id":APP_SHOP_ID,"provider_order_id":str(ORDER),"request_id":request_id(ORDER),"event_digest":r["body_sha256"]}
        self.assertEqual(operational_payment(a,r,f,f,now=NOW)["payment_patch"]["change_for"],50)
        g=copy.deepcopy(f);g["data"]["order_info"].pop("change_for")
        with self.assertRaises(ValueError):operational_payment(a,r,g,g,now=NOW)
    def test_native_completed_can_verify_payment_without_own_collection(self):
        f,r,a=sample("platform")
        f["data"]["order_info"]["status"]=600
        p=operational_payment(a,r,f,f,now=NOW)["payment_patch"]
        self.assertEqual(p["amount_to_collect"],0)
        self.assertEqual(p["provider_platform_store_collection"],20)
        self.assertFalse(p["collect_on_delivery"])
if __name__=="__main__":unittest.main()
