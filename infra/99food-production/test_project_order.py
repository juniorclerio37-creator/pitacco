import copy
import unittest
from project_order import project, request_id
from verify_event import APP_SHOP_ID, SHOP_ID, InvalidEvent

ORDER=5764709462220803681

def fixture(mode="own",method=2,channel=153):
    delivery,fulfillment={"own":(2,0),"platform":(1,0),"pickup":(0,1)}[mode]
    price={"order_price":3000,"items_discount":500,"delivery_discount":200,
           "delivery_price":300,"real_price":3100,"real_pay_price":2800,
           "refund_price":0,"others_fees":{"total_tip_money":100,
           "service_price":150,"coupon_discount":200}}
    if mode=="own":
        price["customer_need_paying_money"]=3050 if method==2 else 0
    if mode=="platform":
        price["shop_paid_money"]=2000 if method==2 else 0
    return {"errno":0,"data":{"order_id":ORDER,"order_info":{
        "order_id":ORDER,"country":"BR","status":200,"order_index":12,
        "shop":{"shop_id":int(SHOP_ID),"app_shop_id":APP_SHOP_ID},
        "pay_method":method,"pay_channel":channel,"delivery_type":delivery,
        "fulfillment_mode":fulfillment,"price":price,"promotions":[
            {"promo_type":2,"promo_discount":500,"shop_subside_price":200}],
        "order_items":[{"name":"Açaí","amount":2,"sku_price":1400,
                        "total_price":3000,"real_price":2500,
                        "sub_item_list":[{"name":"Complemento","amount":1,
                                          "sku_price":100,"total_price":200}]}]}}}

class ProjectionTest(unittest.TestCase):
    def test_own_cash_uses_exact_customer_collection(self):
        p=project(fixture(),str(ORDER))
        self.assertEqual(p["collection_cents"],3050)
        self.assertEqual(p["collection_from"],"customer")
        self.assertEqual(p["price_cents"]["real_price"],3100)
        self.assertEqual(p["other_fees_cents"]["total_tip_money"],100)
        self.assertEqual(p["items"][0]["modifiers"][0]["quantity"],1)
        self.assertEqual(p["promotions"][0]["shop_subside_price"],200)
        self.assertEqual(p["review"],[])
        self.assertFalse(p["operational_write_allowed"])
        self.assertFalse(p["merchant_settlement_verified"])

    def test_online_does_not_collect_total(self):
        p=project(fixture(method=1,channel=212),ORDER)
        self.assertEqual(p["collection_cents"],0)
        self.assertEqual(p["review"],[])

    def test_platform_cash_not_customer_collection(self):
        p=project(fixture("platform"),ORDER)
        self.assertEqual(p["collection_cents"],2000)
        self.assertEqual(p["collection_from"],"platform_courier")
        self.assertEqual(p["logistics"],"marketplace")
        self.assertEqual(p["logistics_provider"],"99food")
        self.assertFalse(p["own_courier_eligible"])
        self.assertFalse(p["partner_dispatch_allowed"])

    def test_missing_collection_remains_unknown(self):
        f=fixture("platform")
        del f["data"]["order_info"]["price"]["shop_paid_money"]
        p=project(f,ORDER)
        self.assertIsNone(p["collection_cents"])
        self.assertIn("collection_amount_missing",p["review"])

    def test_missing_promotions_never_assumed_zero(self):
        f=fixture()
        del f["data"]["order_info"]["promotions"]
        p=project(f,ORDER)
        self.assertIsNone(p["promotions"])
        self.assertIn("promotion_data_missing",p["review"])

    def test_pickup_not_treated_as_delivery(self):
        p=project(fixture("pickup",1,150),ORDER)
        self.assertEqual(p["mode"],"pickup")
        self.assertEqual(p["logistics"],"retirada")
        self.assertFalse(p["own_courier_eligible"])
        self.assertIn("pickup_payment_contract_review",p["review"])

    def test_scope_and_test_marker_rejected(self):
        for k,v in (("order_id",1),("is_test",1),("country","MX")):
            f=fixture()
            f["data"]["order_info"][k]=v
            with self.assertRaises(ValueError):
                project(f,ORDER)

    def test_fractional_money_rejected(self):
        f=fixture()
        f["data"]["order_info"]["price"]["order_price"]=30.50
        with self.assertRaises(ValueError):
            project(f,ORDER)

    def test_stable_id_and_terminal_state(self):
        self.assertEqual(request_id(ORDER),request_id(str(ORDER)))
        self.assertNotEqual(request_id(ORDER),request_id(ORDER+1))
        f=fixture()
        f["data"]["order_info"]["status"]=921
        self.assertTrue(project(f,ORDER)["terminal"])

    def test_item_mismatch_requires_review(self):
        f=fixture()
        f["data"]["order_info"]["price"]["order_price"]=999
        self.assertIn("item_total_mismatch",project(f,ORDER)["review"])

if __name__=="__main__":
    unittest.main()
