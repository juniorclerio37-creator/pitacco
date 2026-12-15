import unittest
from database_adapter import ScopedActionDatabase
from test_multishop_database import Transport
from test_multishop_admission import scope
from project_order import request_id
from test_project_order import ORDER

class ScopedActionDatabaseTest(unittest.TestCase):
    def test_all_action_sql_bound_to_connection(self):
        s=scope(2);t=Transport();d=ScopedActionDatabase(s,t)
        i=s.connection_id
        d.preflight();d.next_action();d.enqueue_auto();d.can_send(i,False);d.reserve(i)
        d.record(i,"acknowledged",0);d.commit(i,200)
        d.reconcile_cancel(ORDER,request_id(ORDER,scope=s),921,1797157691)
        self.assertEqual(len(t.calls),8)
        for sql in t.calls:
            self.assertIn(s.connection_id,sql)
            self.assertIn(s.store_id,sql)
            self.assertIn("_v2(",sql)
        self.assertFalse(hasattr(d,"reserve_own"))
    def test_reject_wrong_cancel_and_invalid_journal_before_sql(self):
        a,b=scope(1),scope(2);t=Transport();d=ScopedActionDatabase(a,t)
        with self.assertRaises(ValueError):
            d.reconcile_cancel(ORDER,request_id(ORDER,scope=b),921,1797157691)
        with self.assertRaises(ValueError):d.record(a.connection_id,"acknowledged",None)
        with self.assertRaises(ValueError):d.record(a.connection_id,"uncertain",0)
        self.assertEqual(t.calls,[])
