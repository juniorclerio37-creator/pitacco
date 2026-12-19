import copy
import unittest
from financial_omission import complete_missing_finance
from test_project_order import fixture
from test_operational_admission import make_row,NOW

class FinancialOmissionTests(unittest.TestCase):
    def test_missing_platform_freight_and_service(self):
        f=fixture("platform")
        g=copy.deepcopy(f)
        price=g["data"]["order_info"]["price"]
        price["delivery_price"]=None
        price["others_fees"]["service_price"]=None
        original=copy.deepcopy(g)
        r=complete_missing_finance(make_row(f),g,now=NOW)
        p=r["data"]["order_info"]["price"]
        self.assertEqual(p["delivery_price"],300)
        self.assertEqual(p["others_fees"]["service_price"],150)
        self.assertEqual(g,original)
    def test_explicit_zero_and_conflicts_are_not_replaced(self):
        f=fixture();g=copy.deepcopy(f)
        p=g["data"]["order_info"]["price"]
        p["delivery_price"]=0;p["real_pay_price"]=1234
        p["customer_need_paying_money"]=None
        r=complete_missing_finance(make_row(f),g,now=NOW)["data"]["order_info"]["price"]
        self.assertEqual(r["delivery_price"],0)
        self.assertEqual(r["real_pay_price"],1234)
        self.assertIsNone(r["customer_need_paying_money"])
    def test_refund_prevents_enrichment(self):
        f=fixture();g=copy.deepcopy(f)
        g["data"]["order_info"]["price"]["refund_price"]=100
        g["data"]["order_info"]["price"]["delivery_price"]=None
        self.assertEqual(complete_missing_finance(make_row(f),g,now=NOW),g)
    def test_status_and_identity_are_not_overwritten(self):
        f=fixture()
        for status in (600,921):
            g=copy.deepcopy(f);g["data"]["order_info"]["status"]=status
            with self.assertRaises(ValueError):complete_missing_finance(make_row(f),g,now=NOW)
        g=copy.deepcopy(f);g["data"]["order_info"]["order_items"][0]["amount"]=1
        with self.assertRaises(ValueError):complete_missing_finance(make_row(f),g,now=NOW)
    def test_invalid_digest_rejected(self):
        f=fixture();row=make_row(f);row["body_sha256"]="0"*64
        with self.assertRaises(ValueError):complete_missing_finance(row,f,now=NOW)
if __name__=="__main__":unittest.main()
