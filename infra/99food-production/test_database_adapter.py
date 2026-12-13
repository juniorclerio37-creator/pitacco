import json
import subprocess
import unittest
from types import SimpleNamespace
from database_adapter import Database,BASE_PGOPTIONS,ADMISSION_PGOPTIONS

class DatabaseTests(unittest.TestCase):
    def test_next_action_excludes_only_validated_uuids(self):
        calls=[]
        def run(args,**kwargs):
            calls.append(kwargs["input"])
            return SimpleNamespace(stdout="null")
        db=Database(run=run)
        id="10000000-0000-4000-8000-000000000001"
        self.assertIsNone(db.next_action(exclude=[id]))
        self.assertIn("q.id NOT IN ('"+id+"'::uuid)",calls[0])
        with self.assertRaises(ValueError):db.next_action(exclude=["unsafe"])
        self.assertEqual(len(calls),1)
    def test_tracking_queue_isolates_telemetry_and_rotates_orders(self):
        calls=[]
        def run(args,**kwargs):
            calls.append(kwargs["input"])
            return SimpleNamespace(stdout="null")
        db=Database(run=run)
        self.assertIsNone(db.next_own_logistics())
        self.assertIn("j.action<>'track'",calls[0])
        self.assertIn("max(j.reserved_at)",calls[0])
        self.assertIn("j.reserved_at>=pos.observed_at",calls[0])
        self.assertIn("interval '60 seconds'",calls[0])
    def test_preflight_does_not_request_privileged_settings(self):
        def run(args,**kwargs):
            self.assertIn("PGOPTIONS=-c statement_timeout=8000 -c lock_timeout=2000",args)
            self.assertNotIn("log_statement"," ".join(args))
            self.assertNotIn("log_min_error_statement"," ".join(args))
            self.assertIn("capture_output",kwargs)
            return SimpleNamespace(stdout='{"enabled":false,"orders_blocked":"false","plan_access":"ready"}')
        self.assertFalse(Database(run=run).preflight()["enabled"])

    def test_private_admission_options_only_on_receipt_connection(self):
        calls=[]
        def run(args,**kwargs):
            calls.append((args,kwargs["input"]))
            return SimpleNamespace(stdout='true' if len(calls)==1 else '{"status":"admitted"}' if len(calls)==2 else 'false')
        db=Database(run=run)
        self.assertTrue(db.admission_privacy_ready())
        self.assertEqual(db.admit("8732707e-e0e4-47af-b930-3e7d2d9042b9","00000000-0000-0000-0000-000000000001","a"*64,1797157691,{"customer":"synthetic"}),{"status":"admitted"})
        self.assertFalse(db.admission_enabled())
        for args,script in calls[:2]:
            self.assertIn("supabase_admin",args)
            self.assertTrue(script.startswith("SET SESSION AUTHORIZATION postgres;\n"))
            self.assertIn("session_user='postgres' AND current_user='postgres'",script)
            self.assertIn("rolsuper",script)
            self.assertIn("PGOPTIONS="+ADMISSION_PGOPTIONS,args)
            self.assertIn("log_parameter_max_length=0",ADMISSION_PGOPTIONS)
            self.assertIn("log_error_verbosity=terse",ADMISSION_PGOPTIONS)
            self.assertIn("current_setting('log_parameter_max_length')='0'",script)
            self.assertNotIn("ALTER SYSTEM",script)
            self.assertNotIn("ALTER ROLE",script)
        self.assertNotIn("supabase_admin",calls[2][0])
        self.assertFalse(calls[2][1].startswith("SET SESSION AUTHORIZATION"))
        self.assertIn("PGOPTIONS="+BASE_PGOPTIONS,calls[2][0])
        self.assertNotIn("log_statement"," ".join(calls[2][0]))
        self.assertNotIn("log_min_error_statement",ADMISSION_PGOPTIONS)

    def test_unsafe_logging_blocks_customer_payload(self):
        calls=[]
        def run(args,**kwargs):
            calls.append(kwargs["input"])
            return SimpleNamespace(stdout=json.dumps({"status":"logging_blocked"}))
        with self.assertRaisesRegex(RuntimeError,"database_payload_logging_not_safe"):
            Database(run=run).admit("8732707e-e0e4-47af-b930-3e7d2d9042b9","00000000-0000-0000-0000-000000000001","a"*64,1797157691,{"customer":"synthetic"})
        self.assertEqual(len(calls),1)
        self.assertNotIn("synthetic",calls[0])
        self.assertIn("log_parameter_max_length_on_error",calls[0])
        self.assertIn("\\if :safe",calls[0])
        self.assertIn("decode($5::text,'base64')",calls[0])
        self.assertIn("\\bind ",calls[0])
        self.assertNotIn("log_min_error_statement",calls[0])

    def test_bind_parameters_only(self):
        def run(args,**kwargs):
            script=kwargs["input"]
            self.assertIn("SELECT pitacco_private.food99_production_admit($1::uuid,$2::uuid,$3::text,$4::bigint",script)
            self.assertIn("\\bind '8732707e-e0e4-47af-b930-3e7d2d9042b9'",script)
            self.assertNotIn("synthetic",script)
            self.assertNotIn("synthetic"," ".join(args))
            return SimpleNamespace(stdout='{"status":"admitted"}')
        self.assertEqual(Database(run=run).admit("8732707e-e0e4-47af-b930-3e7d2d9042b9","00000000-0000-0000-0000-000000000001","a"*64,1797157691,{"customer":"synthetic"}),{"status":"admitted"})

    def test_own_journal_bound_arguments(self):
        calls=[]
        def run(args,**kwargs):
            calls.append(kwargs["input"])
            return SimpleNamespace(stdout="true")
        db=Database(run=run)
        d="10000000-0000-4000-8000-000000000001"
        a="10000000-0000-4000-8000-000000000002"
        j="10000000-0000-4000-8000-000000000003"
        self.assertTrue(db.reserve_own(d,a,"dispatch",200))
        self.assertTrue(db.can_send_own(j,d,a,"dispatch",200))
        self.assertTrue(db.record_own(j,"acknowledged",0))
        self.assertTrue(db.reject_own_code(j,400,12040))
        self.assertTrue(db.commit_own_track(j))
        self.assertTrue(db.commit_own_dispatch(j,d,a,400,1797160000))
        self.assertEqual(len(calls),6)
        self.assertIn("food99_prod_own_reserve",calls[0])
        self.assertIn("'dispatch',200",calls[0])
        for call in calls:
            self.assertNotIn("delivery_code",call)
            self.assertNotIn("auth_token",call)
        with self.assertRaises(ValueError):
            db.reserve_own(d,a,"dispatch');--",200)
        with self.assertRaises(ValueError):
            db.record_own(j,"acknowledged",True)
        with self.assertRaises(ValueError):
            db.commit_own_dispatch(j,d,a,600,1797160000)
        self.assertEqual(len(calls),6)

if __name__=="__main__":
    unittest.main()
