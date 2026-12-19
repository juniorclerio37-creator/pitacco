import copy
import unittest
from completed_finance import prepare_completed_finance
from test_project_order import fixture,ORDER
from test_operational_admission import make_row,NOW
from project_order import request_id
from verify_event import APP_SHOP_ID

def sample(mode="own",method=1):
    f=fixture(mode,method,212 if method==1 else 153)
    i=f["data"]["order_info"];p=i["price"]
    i["status"]=600;i["pay_time"]=NOW-30 if method==1 else 0
    p["others_fees"]["total_tip_money"]=0
    p["real_pay_price"]=2950;p["store_charged_delivery_price"]=400
    if mode=="own" and method==2:p["customer_need_paying_money"]=2950
    row=make_row(f)
    receipt={"source":"99food","environment":"production","external_order_id":str(ORDER),
      "provider_finance_state":"unreconciled","provider_status":600,
      "logistics":"loja" if mode=="own" else "marketplace",
      "provider_operational_payment_verified":True,"provider_pay_channel":i["pay_channel"],
      "payment_online":method==1,"payment_status":"paid" if method==1 else "pending",
      "amount_to_collect":2950/100 if mode=="own" and method==2 else 0,
      "courier_collection":{"received":method==2 and mode=="own"}}
    a={"store_id":APP_SHOP_ID,"provider_order_id":str(ORDER),"request_id":request_id(ORDER),
       "event_digest":row["body_sha256"],"state":"unreconciled","status":"accepted",
       "preparation_status":"completed","receipt":receipt}
    return f,row,a

class CompletedFinanceTests(unittest.TestCase):
    def test_own_and_platform_have_distinct_bases_and_no_repayment(self):
        for mode in ("own","platform"):
            for method in (1,2):
                f,row,a=sample(mode,method);before=copy.deepcopy(a)
                result=prepare_completed_finance(a,row,f,f,now=NOW+3600)
                self.assertEqual(result["base_cents"],2500 if mode=="own" else 1900)
                self.assertEqual(result["gross_cents"],2950 if mode=="own" else 1900)
                self.assertEqual(a,before)
                self.assertIsNone(result["merchant_settlement_cents"])
                self.assertFalse(result["database_write_allowed"])
    def test_requires_both_local_and_official_completion(self):
        for status in (100,200,400,500,921):
            f,row,a=sample();f["data"]["order_info"]["status"]=status
            with self.assertRaises(ValueError):prepare_completed_finance(a,row,f,f,now=NOW)
        f,row,a=sample();a["preparation_status"]="ready"
        with self.assertRaises(ValueError):prepare_completed_finance(a,row,f,f,now=NOW)
    def test_conflicting_amount_or_refund_never_posts(self):
        for key,val in (("items_discount",501),("refund_price",100),("real_pay_price",2951)):
            f,row,a=sample();g=copy.deepcopy(f);g["data"]["order_info"]["price"][key]=val
            with self.assertRaises(ValueError):prepare_completed_finance(a,row,g,g,now=NOW)
    def test_cash_needs_existing_verified_collection(self):
        f,row,a=sample(method=2);a["receipt"]["courier_collection"]["received"]=False
        with self.assertRaises(ValueError):prepare_completed_finance(a,row,f,f,now=NOW)
    def test_unknown_promotion_does_not_block_final_aggregate(self):
        f,row,a=sample();f["data"]["order_info"]["promotions"]=[{"promo_type":999}]
        self.assertEqual(prepare_completed_finance(a,row,f,f,now=NOW)["base_cents"],2500)
    def test_item_price_conflict_is_rejected(self):
        f,row,a=sample();f["data"]["order_info"]["order_items"][0]["sku_price"]=999
        with self.assertRaises(ValueError):prepare_completed_finance(a,row,f,f,now=NOW)
if __name__=="__main__":unittest.main()
