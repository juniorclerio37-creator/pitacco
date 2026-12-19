import copy
import unittest
from test_project_order import fixture
from test_operational_admission import make_row,NOW
from historical_recovery import historical_candidate
from historical_posting import prepare_historical_post
from project_order import request_id
from verify_event import APP_SHOP_ID

def sample(mode="own"):
    f=fixture(mode,method=1,channel=212)
    f["data"]["order_info"]["pay_time"]=NOW-30
    g=copy.deepcopy(f);g["data"]["order_info"]["status"]=600
    row=make_row(f)
    e=historical_candidate(row,g,g,now=NOW)
    journal={k:e[k] for k in ("store_id","provider_order_id","request_id","event_digest","event_timestamp")}
    journal.update(state="captured",evidence=e)
    def prepare(response,oid,raw):
        return {"request_id":request_id(oid),"review":[],"receipt":{
            "source":"99food","environment":"production","external_order_id":oid,
            "provider_status":100,"logistics":"loja" if mode=="own" else "marketplace",
            "payment":"PIX","payment_online":True,"payment_status":"paid",
            "amount_to_collect":0,"collect_on_delivery":False,"payment_on_delivery":False,
            "provider_payment_review":False,"provider_settlement_unverified":True,
            "customer_phone":"synthetic","provider_dispatch":{"latitude":-22.7}}}
    return journal,row,prepare

class HistoricalPostingTests(unittest.TestCase):
    def test_both_modes_completed_and_no_contact_or_route(self):
        for mode in ("own","platform"):
            j,r,p=sample(mode)
            result=prepare_historical_post(j,r,p,p)
            self.assertEqual(result["status"],"accepted")
            self.assertEqual(result["preparation_status"],"completed")
            self.assertEqual(result["receipt"]["provider_status"],600)
            self.assertEqual(result["created_epoch"],r["provider_timestamp"])
            self.assertNotIn("customer_phone",result["receipt"])
            self.assertNotIn("provider_dispatch",result["receipt"])
            self.assertFalse(result["financial_posting_authorized"])
            self.assertFalse(result["database_write_allowed"])
    def test_missing_final_amount_can_preserve_original(self):
        j,r,p=sample("platform")
        j["evidence"]["final_finance_cents"]["amounts"]["delivery_price"]=None
        self.assertEqual(prepare_historical_post(j,r,p,p)["receipt"]["provider_status"],600)
    def test_changed_amount_refund_and_wrong_identity_rejected(self):
        for change in ("amount","refund","identity","state"):
            j,r,p=sample()
            if change=="amount":j["evidence"]["final_finance_cents"]["amounts"]["real_pay_price"]=1
            elif change=="refund":j["evidence"]["final_items"][0]["refunded_quantity"]=1
            elif change=="identity":j["store_id"]="other"
            else:j["state"]="posted"
            with self.assertRaises(ValueError):prepare_historical_post(j,r,p,p)
    def test_original_projector_failure_or_payment_not_confirmed(self):
        j,r,p=sample()
        def bad(*args):return {"review":["original_conflict"],"receipt":None}
        with self.assertRaises(ValueError):prepare_historical_post(j,r,bad,bad)
        def unpaid(*args):
            q=p(*args);q["receipt"]["payment_status"]="pending";return q
        with self.assertRaises(ValueError):prepare_historical_post(j,r,unpaid,unpaid)
if __name__=="__main__":unittest.main()
