import json
import unittest
from test_platform_financial import platform_live_shape
from test_project_order import ORDER
from verify_event import APP_ID, APP_SHOP_ID
from platform_receipt import prepare_platform_receipt

def pair():
    d=platform_live_shape()
    d["data"]["order_info"]["status"]=100
    e=platform_live_shape()
    o=e["data"]["order_info"]
    o.update(status=100,pay_time=1797157691,
             receive_address={"first_name":"Cliente sintético"})
    o["price"].update(delivery_price=0,shop_paid_money=0)
    return d,{"app_id":int(APP_ID),"app_shop_id":APP_SHOP_ID,
              "type":"orderNew","timestamp":1797157691,"data":e["data"]}

def prepare(d,e):
    return prepare_platform_receipt(d,ORDER,json.dumps(e).encode())

class NativeReceiptTests(unittest.TestCase):
    def test_live_online_shape(self):
        d,e=pair()
        r=prepare(d,e)
        self.assertEqual(r["review"],[])
        r=r["receipt"]
        self.assertEqual(r["logistics"],"marketplace")
        self.assertEqual(r["provider_product_net"],19.95)
        self.assertEqual(r["provider_merchant_rule_basis"],9.97)
        self.assertIsNone(r["total"])
        self.assertIsNone(r["provider_gross"])
        self.assertEqual(r["delivery_fee_customer"],0)
        self.assertEqual(r["payment_status"],"paid")
        self.assertEqual(r["amount_to_collect"],0)
        self.assertFalse(r["collect_on_delivery"])
        self.assertNotIn("provider_dispatch",r)
    def test_already_accepted_reconciled(self):
        d,e=pair()
        d["data"]["order_info"]["status"]=200
        self.assertEqual(prepare(d,e)["receipt"]["provider_status"],200)
    def test_offline_platform_never_collects_with_store_courier(self):
        for channel in (153,154,262,263,264):
            d,e=pair()
            for x in (d,e):
                o=x["data"]["order_info"]
                o.update(pay_method=2,pay_channel=channel,pay_time=0)
                o["price"]["shop_paid_money"]=2000
            r=prepare(d,e)
            self.assertEqual(r["review"],[])
            self.assertEqual(r["receipt"]["payment_status"],"pending")
            self.assertEqual(r["receipt"]["amount_to_collect"],0)
            self.assertEqual(r["receipt"]["provider_platform_store_collection"],20)
            self.assertFalse(r["receipt"]["collect_on_delivery"])
            d["data"]["order_info"]["price"]["shop_paid_money"]=1000
            self.assertIn("platform_collection_review",prepare(d,e)["review"])
    def test_conflicting_scope(self):
        d,e=pair();e["app_shop_id"]="other"
        with self.assertRaises(ValueError):prepare(d,e)
    def test_conflicting_financial_data(self):
        d,e=pair()
        d["data"]["order_info"]["price"]["items_discount"]=100
        with self.assertRaises(ValueError):prepare(d,e)
    def test_collection_evidence_required(self):
        d,e=pair()
        del e["data"]["order_info"]["price"]["shop_paid_money"]
        self.assertIn("platform_online_payment_required",prepare(d,e)["review"])
    def test_explicit_customer_total_preserved(self):
        d,e=pair()
        d["data"]["order_info"]["price"]["real_pay_price"]=2105
        self.assertEqual(prepare(d,e)["receipt"]["total"],21.05)
if __name__=="__main__":
    unittest.main()
