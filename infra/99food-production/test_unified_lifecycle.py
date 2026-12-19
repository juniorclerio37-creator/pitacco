import copy
import unittest
from lifecycle_projection import project_admitted_lifecycle
from test_project_order import fixture,ORDER
from test_operational_admission import make_row,NOW
from test_operational_payment import sample
from unified_finance_host import payment_round

class ProofDB:
    def __init__(self,proof):self.proof=proof;self.calls=0
    def query(self,sql):
        self.calls+=1
        return True if self.calls==1 else self.proof

class UnifiedLifecycleTests(unittest.TestCase):
    def test_sparse_finance_only_with_journal(self):
        f=fixture();f["data"]["order_info"]["price"]=None
        for proof in (None,{"mode":"marketplace","number":"12"},{"mode":"loja","number":"13"}):
            with self.assertRaises(ValueError):project_admitted_lifecycle(f,ORDER,database=ProofDB(proof))
        p=project_admitted_lifecycle(f,ORDER,database=ProofDB({"mode":"loja","number":"12"}))
        self.assertEqual(p["provider_status"],200)
        self.assertNotIn("collection_cents",p)
    def test_scope_stays_strict(self):
        f=fixture();f["data"]["order_info"]["price"]=None;f["data"]["order_info"]["shop"]["shop_id"]=1
        with self.assertRaises(ValueError):project_admitted_lifecycle(f,ORDER,database=ProofDB({"mode":"loja","number":"12"}))
    def test_legacy_requires_no_database(self):
        db=ProofDB(None)
        self.assertEqual(project_admitted_lifecycle(fixture(),ORDER,database=db)["collection_cents"],3050)
        self.assertEqual(db.calls,0)
    def test_payment_lane_continues_after_missing_original(self):
        f,row,a=sample()
        class DB:
            def __init__(self):self.claims=0;self.saved=[]
            def claim_payment(self):
                self.claims+=1
                return {"status":"claimed","admission":a} if self.claims<=2 else {"status":"empty"}
            def verify_payment(self,c):self.saved.append(c);return "verified"
        class Reader:
            def detail(self,oid):return copy.deepcopy(f)
        db=DB();seen=[]
        def load(a):
            seen.append(a)
            return row if len(seen)>1 else None
        counts=payment_round(db,Reader(),load,now=lambda:NOW)
        self.assertEqual(counts,{"original_unavailable":1,"verified":1,"empty":1})
        self.assertEqual(db.saved[0]["payment_patch"]["amount_to_collect"],30.50)
if __name__=="__main__":unittest.main()
