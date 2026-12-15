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
