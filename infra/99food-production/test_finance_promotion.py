import copy
import unittest
from test_project_order import fixture,ORDER
from test_operational_admission import make_row,NOW
from project_order import request_id
from verify_event import APP_SHOP_ID
from finance_promotion import prepare_finance_promotion

def sample(mode="own"):
    f=fixture(mode)
    row=make_row(f)
    local={"source":"99food","environment":"production","external_order_id":str(ORDER),
           "provider_finance_state":"unreconciled","logistics":"loja" if mode=="own" else "marketplace",
           "provider_status":200,"address":"Local preserved","items":[{"name":"Original"}]}
    admission={"store_id":APP_SHOP_ID,"provider_order_id":str(ORDER),"request_id":request_id(ORDER),
               "event_digest":row["body_sha256"],"state":"unreconciled","receipt":local}
    def projector(response,oid,raw):
        return {"request_id":request_id(oid),"review":[],"receipt":{
            "source":"99food","environment":"production","external_order_id":oid,
            "logistics":local["logistics"],"provider_status":response["data"]["order_info"]["status"],
            "provider_payment_review":False,"provider_settlement_unverified":True,
            "payment":"CASH","payment_status":"pending","payment_online":False,
            "subtotal":30,"discount":0,"total":30.50,"amount_to_collect":30.50,
            "address":"Do not replace","items":[{"name":"Do not replace"}],
            "customer_phone":"Do not replace"}}
    return f,row,admission,projector

def promote(f,row,a,p,second=None):
    return prepare_finance_promotion(a,row,f,second or f,now=NOW,prepare_own=p,prepare_platform=p)

class FinancePromotionTests(unittest.TestCase):
    def test_only_financial_fields_promoted(self):
        for mode in ("own","platform"):
            f,row,a,p=sample(mode);before=copy.deepcopy(a)
            c=promote(f,row,a,p);patch=c["financial_patch"]
            self.assertEqual(patch["total"],30.50)
            for k in ("address","items","provider_status","customer_phone","source","logistics","provider_finance_state"):
                self.assertNotIn(k,patch)
            self.assertEqual(a,before)
            self.assertFalse(c["database_write_allowed"])
            self.assertFalse(c["merchant_settlement_verified"])
    def test_review_or_unstable_projection_never_promotes(self):
        f,row,a,p=sample()
        def review(*args):return {"review":["unknown"],"receipt":None}
        with self.assertRaises(ValueError):promote(f,row,a,review)
        calls=[]
        def changing(*args):
            calls.append(1);v=p(*args);v["receipt"]["total"]=len(calls);return v
        with self.assertRaises(ValueError):promote(f,row,a,changing)
    def test_terminal_and_wrong_identity_never_promotes(self):
        f,row,a,p=sample()
        g=copy.deepcopy(f);g["data"]["order_info"]["status"]=600
        with self.assertRaises(ValueError):promote(g,row,a,p)
        a["receipt"]["external_order_id"]="999"
        with self.assertRaises(ValueError):promote(f,row,a,p)
    def test_wrong_journal_and_malformed_original_rejected(self):
        f,row,a,p=sample();a["event_digest"]="0"*64
        with self.assertRaises(ValueError):promote(f,row,a,p)
if __name__=="__main__":unittest.main()
