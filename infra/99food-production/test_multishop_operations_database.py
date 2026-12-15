import unittest
from database_adapter import ScopedOperationsDatabase
from test_multishop_database import Transport
from test_multishop_admission import scope
from test_project_order import ORDER
from project_order import request_id

class OperationsDatabaseTest(unittest.TestCase):
    def test_native_and_own_operations_use_exact_binding(self):
        s=scope(2);t=Transport();d=ScopedOperationsDatabase(s,t);rid=request_id(ORDER,scope=s)
        i=s.connection_id;actor=s.store_id
        d.partner_enabled();d.native_candidates();d.complete_native(ORDER,rid,1797157691,1797157692)
        d.record_partner(ORDER,rid,1797157691,140,400,1797157692)
        d.next_own_logistics();d.load_own_code(i,actor);d.load_own_logistics(i,actor,"track");d.recover_own_code(i,actor)
        d.reserve_own(i,actor,"track",400);d.can_send_own(i,i,actor,"track",400)
        d.record_own(i,"acknowledged",0);d.commit_own_track(i)
        d.commit_own_dispatch(i,i,actor,400,1797157692);d.commit_own_code(i,i,actor,600,1797157692)
        for query in t.calls:
            self.assertIn(s.connection_id,query)
            self.assertIn(s.store_id,query)
        self.assertEqual(len(t.calls),14)
    def test_rider_uses_bound_privacy_transport(self):
        s=scope(1);t=Transport();d=ScopedOperationsDatabase(s,t)
        d.record_rider(ORDER,request_id(ORDER,scope=s),1797157691,140,400,1797157692,"Synthetic rider","21000000000")
        script,private=t.calls[-1]
        self.assertTrue(private)
        self.assertIn(s.connection_id,script)
        self.assertNotIn("Synthetic rider",script)
