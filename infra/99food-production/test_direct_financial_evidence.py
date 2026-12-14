import copy
import unittest
from test_project_order import fixture
from test_operational_admission import make_row,NOW
from direct_financial_evidence import direct_financial_evidence

class FinancialEvidenceTests(unittest.TestCase):
    def test_new_channel_and_promotion_do_not_remove_known_total(self):
        f=fixture("own")
        i=f["data"]["order_info"]
        i["pay_channel"]=98765
        i["promotions"]=[{"promo_type":789,"promo_discount":500}]
        r=direct_financial_evidence(make_row(f),f,f,now=NOW)
        self.assertEqual(r["customer_total_cents"],2800)
        self.assertEqual(r["own_customer_collection_cents"],3050)
        self.assertEqual(r["payment_channel"],98765)
        self.assertIsNone(r["merchant_settlement_cents"])
        self.assertFalse(r["collection_authorized"])
    def test_explicit_zero_is_not_missing(self):
        f=fixture()
        i=f["data"]["order_info"]
        i["price"]["real_pay_price"]=0
        del i["price"]["real_price"]
        i["price"]["others_fees"]=None
        r=direct_financial_evidence(make_row(f),f,f,now=NOW)
        self.assertEqual(r["customer_total_cents"],0)
        self.assertIsNone(r["provider_gross_cents"])
        self.assertIsNone(r["fees_cents"]["service_price"])
    def test_disagreement_is_not_fabricated(self):
        f=fixture()
        g=copy.deepcopy(f)
        g["data"]["order_info"]["price"]["real_pay_price"]=999
        r=direct_financial_evidence(make_row(f),f,g,now=NOW)
        self.assertIsNone(r["customer_total_cents"])
        self.assertEqual(r["amounts_cents"]["order_price"],3000)
        self.assertFalse(r["accounting_authorized"])
    def test_platform_collection_is_not_customer_collection(self):
        f=fixture("platform")
        r=direct_financial_evidence(make_row(f),f,f,now=NOW)
        self.assertEqual(r["platform_store_collection_cents"],2000)
        self.assertIsNone(r["own_customer_collection_cents"])
if __name__=="__main__":unittest.main()
