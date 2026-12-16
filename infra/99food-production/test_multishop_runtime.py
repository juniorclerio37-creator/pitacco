import unittest
from contextlib import contextmanager
from multishop_runtime import validate_records,verified_accounts,run_all,run_account,parse_instance,select_account
from test_multishop_admission import scope

def row(i):
    s=scope(i)
    return dict(store_id=s.store_id,connection_id=s.connection_id,app_id=s.app_id,
        app_shop_id=s.app_shop_id,shop_id=s.shop_id,slot=i,environment="production",
        authorized=True,cutover=1797157690,actions=True,logistics=True)

class DB:
    def __init__(self,records):self.records=records
    def query(self,q):return self.records

class RuntimeTest(unittest.TestCase):
    def test_only_exact_live_bindings_eligible(self):
        records=[row(i) for i in (1,2,3)]
        manifest=dict(enabled=True,accounts=records)
        live=[records[0],dict(records[1],actions=False)]
        self.assertEqual(list(verified_accounts(manifest,DB(live))),[records[0]["connection_id"]])
        self.assertEqual(verified_accounts(dict(manifest,enabled=False),DB(live)),{})
    def test_failure_isolated_and_no_retry(self):
        accounts=validate_records([row(i) for i in (1,2,3)])
        calls=[]
        def run(s,r,lane):
            calls.append(s.connection_id)
            if r["slot"]==2:raise RuntimeError("synthetic failure")
            return {"status":"round"}
        self.assertEqual(run_all(accounts,"intake",run),{"round":2,"review":1})
        self.assertEqual(len(set(calls)),3)
    def test_disabled_before_token_or_lock(self):
        s=scope(1)
        class Disabled:
            def admission_enabled(self):return False
        def fail(*args,**kwargs):self.fail("unexpected token or lock")
        self.assertEqual(run_account(s,row(1),"actions",db_factory=lambda _:Disabled(),lock=fail,token=fail),{"status":"disabled"})
    def test_duplicate_registry_rejected(self):
        with self.assertRaises(ValueError):validate_records([row(1),row(1)])
    def test_independent_service_instance(self):
        accounts=validate_records([row(i) for i in (1,2,3)])
        s=scope(2)
        lane,connection=parse_instance("payment:"+s.connection_id)
        self.assertEqual(lane,"payment")
        self.assertEqual(list(select_account(accounts,connection)),[s.connection_id])
        self.assertEqual(select_account(accounts,"00000000-0000-4000-8000-000000000099"),{})
        with self.assertRaises(ValueError):parse_instance("payment:../credentials")
        with self.assertRaises(ValueError):parse_instance("unknown:"+s.connection_id)
