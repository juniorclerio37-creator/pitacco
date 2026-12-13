import json
import subprocess
import unittest
from types import SimpleNamespace
from database_adapter import Database

class DatabaseTests(unittest.TestCase):
    def test_preflight_does_not_request_privileged_settings(self):
        def run(args,**kwargs):
            self.assertIn("PGOPTIONS=-c statement_timeout=8000 -c lock_timeout=2000",args)
            self.assertNotIn("log_statement"," ".join(args))
            self.assertNotIn("log_min_error_statement"," ".join(args))
            self.assertIn("capture_output",kwargs)
            return SimpleNamespace(stdout='{"enabled":false,"orders_blocked":"false","plan_access":"ready"}')
        self.assertFalse(Database(run=run).preflight()["enabled"])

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

if __name__=="__main__":
    unittest.main()
