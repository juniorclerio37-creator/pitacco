import unittest
from copy import deepcopy
from own_promotion_reconciliation import reconcile_item_promotion

def observed():
    return {"mode":"own","payment_method":2,"collection_cents":3004,
            "price_cents":{"order_price":3990,"items_discount":1995,
               "delivery_discount":0,"delivery_price":899,"real_pay_price":3004,
               "real_price":3004,"refund_price":0,"meal_top_up_price":None,
               "in_sale_refund_to_c_fee":0},
            "other_fees_cents":{"service_price":110,"coupon_discount":1995,
               "small_order_price":0,"total_tip_money":0,"meal_top_up_price":0},
            "promotions":[{"promo_type":2,"promo_discount":1995,"shop_subside_price":1596}]}

class OwnPromotionTests(unittest.TestCase):
    def test_observed_order_shape(self):
        result=reconcile_item_promotion(observed())
        self.assertEqual(result["customer_total_cents"],3004)
        self.assertEqual(result["collection_cents"],3004)
        self.assertEqual(result["product_discount_cents"],1995)
        self.assertEqual(result["shop_subsidy_cents"],1596)
        self.assertEqual(result["remaining_promotion_cents"],399)
        self.assertFalse(result["merchant_settlement_verified"])

    def test_no_double_coupon(self):
        p=observed()
        p["other_fees_cents"]["coupon_discount"]=0
        self.assertEqual(reconcile_item_promotion(p)["customer_total_cents"],3004)

    def test_fail_closed(self):
        changes=[
            ("price_cents","real_pay_price",1009),
            ("price_cents","delivery_discount",100),
            ("price_cents","items_discount",2000),
            ("other_fees_cents","coupon_discount",500),
            ("other_fees_cents","service_price",None),
            ("other_fees_cents","total_tip_money",200),
            ("price_cents","refund_price",100),
            ("promotions",0,{"promo_type":3,"promo_discount":1995,"shop_subside_price":1596}),
            ("promotions",0,{"promo_type":2,"promo_discount":1995,"shop_subside_price":2000}),
        ]
        for section,key,value in changes:
            with self.subTest(section=section,key=key,value=value):
                p=deepcopy(observed())
                p[section][key]=value
                with self.assertRaises(ValueError):
                    reconcile_item_promotion(p)

    def test_wrong_collection_rejected(self):
        p=observed()
        p["collection_cents"]=1009
        with self.assertRaisesRegex(ValueError,"collection_reconciliation"):
            reconcile_item_promotion(p)

    def test_online_zero_collection(self):
        p=observed()
        p.update(payment_method=1,collection_cents=0)
        self.assertEqual(reconcile_item_promotion(p)["collection_cents"],0)

if __name__=="__main__":
    unittest.main()
