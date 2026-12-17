import unittest
from database_adapter import ScopedAdmissionDatabase
from test_multishop_admission import scope, event, detail
from project_order import request_id
from pitacco_receipt import prepare_receipt
from test_project_order import ORDER

class Transport:
    def __init__(self):
        self.calls=[]
        self.result={"status":"admitted"}
    def admission_privacy_ready(self):return True
    def query(self,sql):
        self.calls.append(sql)
        return True
    def _execute(self,script,*,private_admission=False):
        self.calls.append((script,private_admission))
        return self.result

class ScopedDatabaseTests(unittest.TestCase):
    def test_bound_transport_and_no_fallback(self):
        s=scope(1);t=Transport();db=ScopedAdmissionDatabase(s,t)
        r=prepare_receipt(detail(s),ORDER,scope=s)["receipt"]
        q=request_id(ORDER,scope=s)
        self.assertTrue(db.admission_enabled())
        self.assertTrue(db.admitted(ORDER,q))
        self.assertEqual(db.admit(s.store_id,q,"a"*64,1797157691,r),{"status":"admitted"})
        statement,private=t.calls[-1]
        self.assertTrue(private)
        self.assertIn("marketplace_99food_admit_v2($1::uuid,$2::uuid,$3::uuid",statement)
        self.assertIn(s.connection_id,statement)
        self.assertNotIn("Cliente",statement)
        self.assertFalse(hasattr(db,"next_action"))
        self.assertFalse(hasattr(db,"reserve_own"))
    def test_reject_cross_account_before_sql(self):
        a,b=scope(1),scope(2);t=Transport();db=ScopedAdmissionDatabase(a,t)
        r=prepare_receipt(detail(b),ORDER,scope=b)["receipt"]
        with self.assertRaises(ValueError):
            db.admit(a.store_id,request_id(ORDER,scope=b),"b"*64,1797157691,r)
        self.assertFalse(db.admitted(ORDER,request_id(ORDER,scope=b)))
        self.assertEqual(t.calls,[])
    def test_privacy_gate_no_fallback(self):
        s=scope(1);t=Transport();db=ScopedAdmissionDatabase(s,t)
        t.result={"status":"logging_blocked"}
        with self.assertRaises(RuntimeError):
            db.admit(s.store_id,request_id(ORDER,scope=s),"c"*64,1797157691,prepare_receipt(detail(s),ORDER,scope=s)["receipt"])
        self.assertEqual(len(t.calls),1)

    def test_operational_receipt_descriptive_values_survive_transport(self):
        import base64,json,re
        from test_scoped_operational_admission import event,Reader
        from scoped_operational_admission import process
        for i in (1,2,3):
            s=scope(i);t=Transport();db=ScopedAdmissionDatabase(s,t)
            d=detail(s)
            result=process(event(s),Reader(s,d,d),db.admit_operational,scope=s,now=lambda:1797157695)
            self.assertEqual(result,{"status":"admitted"})
            statement,private=t.calls[-1]
            self.assertTrue(private)
            encoded=re.search(r"\\bind .* '([A-Za-z0-9+/=]+)'",statement).group(1)
            r=json.loads(base64.b64decode(encoded))
            self.assertEqual(r["total"],34.5)
            self.assertIsNone(r["amount_to_collect"])
            for bad in ({"subtotal":-1},{"total":"34.50"},{"payment":"CASH"},{"amount_to_collect":34.5},{"provider_merchant_rule_basis":1}):
                n=len(t.calls)
                with self.assertRaises(ValueError):
                    db.admit_operational(s.store_id,request_id(ORDER,scope=s),"a"*64,1797157691,dict(r,**bad))
                self.assertEqual(len(t.calls),n)
