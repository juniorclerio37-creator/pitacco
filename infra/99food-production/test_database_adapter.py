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
            return SimpleNamespace(stdout=json.dumps({"statement":"none","duration":"-1","sample":"-1","error":"error"}))
        with self.assertRaisesRegex(RuntimeError,"database_payload_logging_not_safe"):
            Database(run=run).admit("8732707e-e0e4-47af-b930-3e7d2d9042b9","00000000-0000-0000-0000-000000000001","a"*64,1797157691,{"customer":"synthetic"})
        self.assertEqual(len(calls),1)
        self.assertNotIn("synthetic",calls[0])

if __name__=="__main__":
    unittest.main()
