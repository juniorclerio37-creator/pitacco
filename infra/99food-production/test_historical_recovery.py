import copy
import unittest
from test_project_order import fixture
from test_operational_admission import make_row,NOW
from historical_recovery import historical_candidate

class HistoricalRecoveryTests(unittest.TestCase):
    def completed(self,mode="own"):
        f=fixture(mode);g=copy.deepcopy(f)
        g["data"]["order_info"]["status"]=600
        return f,g
    def test_completed_order_is_history_only(self):
        f,g=self.completed()
        g["data"]["order_info"]["price"]["customer_need_paying_money"]=0
        r=historical_candidate(make_row(f),g,g,now=NOW)
        self.assertEqual(r["provider_status"],600)
        self.assertEqual(r["original_finance_cents"]["amounts"]["customer_need_paying_money"],3050)
        self.assertEqual(r["final_finance_cents"]["amounts"]["customer_need_paying_money"],0)
        self.assertIsNone(r["merchant_settlement_cents"])
        for key in ("reopen_allowed","print_allowed","courier_assignment_allowed","collection_authorized","accounting_authorized","database_write_allowed"):
            self.assertFalse(r[key])
    def test_pending_cancelled_and_changed_mode_rejected(self):
        f,g=self.completed()
        for status in (100,200,921):
            h=copy.deepcopy(g);h["data"]["order_info"]["status"]=status
            with self.assertRaises(ValueError):historical_candidate(make_row(f),g,h,now=NOW)
        h=copy.deepcopy(g);h["data"]["order_info"]["delivery_type"]=1
        with self.assertRaises(ValueError):historical_candidate(make_row(f),h,h,now=NOW)
    def test_final_financial_disagreement_is_not_zero(self):
        f,g=self.completed("platform")
        h=copy.deepcopy(g);h["data"]["order_info"]["price"]["real_pay_price"]=99
        r=historical_candidate(make_row(f),g,h,now=NOW)
        self.assertIsNone(r["final_finance_cents"]["amounts"]["real_pay_price"])
    def test_expired_or_wrong_digest_rejected(self):
        f,g=self.completed();r=make_row(f)
        with self.assertRaises(ValueError):historical_candidate(r,g,g,now=NOW+90000)
        r["body_sha256"]="0"*64
        with self.assertRaises(ValueError):historical_candidate(r,g,g,now=NOW)
    def test_final_refunded_quantity_is_preserved(self):
        f,g=self.completed()
        g["data"]["order_info"]["order_items"][0]["submit_refund_amount"]=1
        r=historical_candidate(make_row(f),g,g,now=NOW)
        self.assertEqual(r["original_items"][0]["refunded_quantity"],0)
        self.assertEqual(r["final_items"][0]["refunded_quantity"],1)
        self.assertFalse(r["collection_authorized"])
if __name__=="__main__":unittest.main()
