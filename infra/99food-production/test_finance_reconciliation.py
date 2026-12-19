import copy
import unittest
from test_project_order import fixture,ORDER
from test_operational_admission import make_row,NOW
from project_order import request_id
from verify_event import APP_SHOP_ID
from finance_reconciliation import reconciliation_evidence

def reconcile(f,first=None,second=None,row=None,admission=None,now=NOW):
    row=row or make_row(f)
    admission=admission or {"store_id":APP_SHOP_ID,"provider_order_id":str(ORDER),
        "request_id":request_id(ORDER),"event_digest":row["body_sha256"]}
    return reconciliation_evidence(admission,row,first or f,second or first or f,now=now)

class ReconciliationTests(unittest.TestCase):
    def test_late_amount_is_filled_only_by_two_agreeing_reads(self):
        original=fixture();del original["data"]["order_info"]["price"]["customer_need_paying_money"]
        fresh=fixture()
        r=reconcile(original,fresh)
        self.assertEqual(r["payment_evidence"]["collection_cents"],3050)
        self.assertEqual(r["payment_evidence"]["collection_from"],"customer")
        self.assertIsNone(r["merchant_settlement_cents"])
        self.assertFalse(r["collection_authorized"])
        changed=copy.deepcopy(fresh);changed["data"]["order_info"]["price"]["customer_need_paying_money"]=3100
        r=reconcile(original,fresh,changed)
        self.assertEqual(r["payment_evidence"]["state"],"unknown")
    def test_conflicting_original_amount_is_never_replaced(self):
        original=fixture();fresh=copy.deepcopy(original)
        fresh["data"]["order_info"]["price"]["customer_need_paying_money"]=10
        r=reconcile(original,fresh)
        self.assertIsNone(r["payment_evidence"]["collection_cents"])
        self.assertEqual(r["payment_evidence"]["state"],"unknown")
    def test_platform_payment_is_not_customer_collection(self):
        r=reconcile(fixture("platform"))
        self.assertEqual(r["payment_evidence"]["collection_from"],"platform_courier")
        self.assertEqual(r["payment_evidence"]["collection_cents"],2000)
    def test_unknown_promo_does_not_erase_payment_evidence(self):
        f=fixture();f["data"]["order_info"]["promotions"]=[{"promo_type":888}]
        f["data"]["order_info"]["pay_time"]=NOW-25
        r=reconcile(f)
        self.assertEqual(r["payment_evidence"]["state"],"collect")
        self.assertEqual(r["payment_evidence"]["method"],"CASH")
    def test_online_needs_explicit_zero_and_payment_time(self):
        f=fixture(method=1,channel=212)
        self.assertEqual(reconcile(f)["payment_evidence"]["state"],"unknown")
        f["data"]["order_info"]["pay_time"]=NOW-10
        self.assertEqual(reconcile(f)["payment_evidence"]["state"],"paid")
        f["data"]["order_info"]["price"]["customer_need_paying_money"]=1
        self.assertEqual(reconcile(f)["payment_evidence"]["state"],"unknown")
    def test_wrong_admission_and_terminal_cancellation_rejected(self):
        f=fixture()
        with self.assertRaises(ValueError):reconcile(f,admission={"store_id":"other"})
        cancelled=copy.deepcopy(f);cancelled["data"]["order_info"]["status"]=921
        with self.assertRaises(ValueError):reconcile(f,cancelled)
    def test_later_completed_order_can_supply_evidence_without_reopening(self):
        f=fixture();completed=copy.deepcopy(f);completed["data"]["order_info"]["status"]=600
        r=reconcile(f,completed,now=NOW+90000)
        self.assertEqual(r["provider_status"],600)
        self.assertFalse(r["database_write_allowed"])
    def test_unknown_channel_stays_unknown(self):
        f=fixture(channel=888)
        self.assertEqual(reconcile(f)["payment_evidence"]["state"],"unknown")
    def test_conflicting_change_never_disappears(self):
        f=fixture();f["data"]["order_info"]["change_for"]=5000
        g=copy.deepcopy(f);g["data"]["order_info"]["change_for"]=6000
        self.assertEqual(reconcile(f,g)["payment_evidence"]["state"],"unknown")
        self.assertEqual(reconcile(f)["payment_evidence"]["change_for_cents"],5000)
    def test_malformed_original_is_not_treated_as_absent(self):
        fresh=fixture()
        for value in ("unknown",-1,True):
            original=copy.deepcopy(fresh)
            original["data"]["order_info"]["price"]["customer_need_paying_money"]=value
            with self.assertRaises(ValueError):reconcile(original,fresh)
    def test_conflicting_original_envelope_is_not_treated_as_absent(self):
        f=fixture()
        original=copy.deepcopy(f)
        original["data"]["price"]=dict(original["data"]["order_info"]["price"],customer_need_paying_money=1)
        with self.assertRaises(ValueError):reconcile(original,f)
    def test_unknown_online_channel_cannot_authorize_paid_evidence(self):
        f=fixture(method=1,channel=212)
        f["data"]["order_info"]["pay_time"]=NOW-10
        f["data"]["order_info"]["pay_channel"]=None
        self.assertEqual(reconcile(f)["payment_evidence"]["state"],"unknown")
if __name__=="__main__":unittest.main()

