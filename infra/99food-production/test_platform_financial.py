import unittest
from test_project_order import fixture, ORDER
from platform_financial import native_financial_preview

def platform_live_shape():
    f=fixture("platform",method=1,channel=212)
    o=f["data"]["order_info"]
    o["price"]={
        "order_price":3990,"items_discount":1995,"delivery_discount":499,
        "store_charged_delivery_price":499,"refund_price":0,
        "in_sale_refund_to_c_fee":0,
        "others_fees":{"service_price":110,"meal_top_up_price":0},
    }
    o["promotions"]=[
        {"promo_type":2,"promo_discount":1995,"shop_subside_price":1596},
        {"promo_type":3,"promo_discount":499,"shop_subside_price":199},
    ]
    o["order_items"]=[{"name":"Produto sintético","amount":1,
        "sku_price":3990,"total_price":3990,"real_price":1995}]
    return f

class NativeFinancialTests(unittest.TestCase):
    def test_real_shape_without_customer_total(self):
        p=native_financial_preview(platform_live_shape(),ORDER)
        self.assertEqual(p["product_subtotal_cents"],3990)
        self.assertEqual(p["product_net_cents"],1995)
        self.assertEqual(p["merchant_rule_basis_cents"],997)
        self.assertEqual(p["item_shop_subsidy_cents"],1596)
        self.assertEqual(p["freight_shop_subsidy_cents"],199)
        self.assertEqual(p["store_charged_freight_cents"],499)
        self.assertIsNone(p["customer_total_cents"])
        self.assertIsNone(p["customer_freight_cents"])
        self.assertIsNone(p["provider_gross_cents"])
        self.assertIsNone(p["platform_courier_to_store_cents"])
        self.assertFalse(p["own_courier_collection_allowed"])
        self.assertFalse(p["own_assignment_allowed"])
        self.assertFalse(p["operational_write_allowed"])
        self.assertIn("customer_total_not_provided",p["review"])
    def test_missing_store_freight_does_not_fabricate_basis(self):
        f=platform_live_shape()
        del f["data"]["order_info"]["price"]["store_charged_delivery_price"]
        p=native_financial_preview(f,ORDER)
        self.assertIsNone(p["merchant_rule_basis_cents"])
        self.assertIn("financial_basis_incomplete",p["review"])
    def test_basis_is_not_negative(self):
        f=platform_live_shape()
        f["data"]["order_info"]["price"]["store_charged_delivery_price"]=5000
        self.assertEqual(native_financial_preview(f,ORDER)["merchant_rule_basis_cents"],0)
    def test_rejects_wrong_scope(self):
        with self.assertRaises(ValueError):
            native_financial_preview(fixture(),ORDER)
    def test_inconsistent_subsidy(self):
        f=platform_live_shape()
        f["data"]["order_info"]["promotions"][0]["shop_subside_price"]=2000
        p=native_financial_preview(f,ORDER)
        self.assertIsNone(p["item_shop_subsidy_cents"])
        self.assertIn("promotion_reconciliation",p["review"])
    def test_offline_unknown_collection_not_zero(self):
        f=platform_live_shape()
        f["data"]["order_info"].update(pay_method=2,pay_channel=153)
        p=native_financial_preview(f,ORDER)
        self.assertIsNone(p["platform_courier_to_store_cents"])
        self.assertIn("platform_payment_amount_not_provided",p["review"])

if __name__=="__main__":
    unittest.main()
