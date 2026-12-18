import pathlib
import tempfile
import unittest
from unittest.mock import patch
import multishop_auto_enrollment as m

ROW = {"store_id": "10000000-0000-4000-8000-000000000001",
       "connection_id": "20000000-0000-4000-8000-000000000001",
       "claim": "30000000-0000-4000-8000-000000000001", "shop_id": "900001"}
SECRET = b"synthetic-secret-not-real"

class DB:
    def __init__(self, row=ROW, ready=True, deny=False):
        self.row, self.ready, self.deny = row, ready, deny
        self.calls = []
    def admission_privacy_ready(self):
        return self.ready
    def query(self, sql):
        self.calls.append(sql)
        if sql == m.CLAIM:
            return self.row
        if sql.startswith("SELECT jsonb_build_object('state',c.state,"):
            return {"state":"pending", "shop_id":ROW["shop_id"], "scope_app":None,
                    "scope_app_shop":None,"scope_enabled":False,"runtime_active":False}
        if "prepare_reviewed_v2" in sql:
            if self.deny: raise RuntimeError("review changed")
            return "40000000-0000-4000-8000-000000000001"
        if "enrollment_unconfirmed_v2" in sql:
            return True
        raise AssertionError(sql)

class TestEnrollment(unittest.TestCase):
    def run_case(self, db, fetch):
        with tempfile.TemporaryDirectory() as tmp:
            # The real coordinator is exercised. Only the filesystem vault
            # encryption is mocked, retaining its exact provider verifier.
            def stage(root, account, secret, token, expiry, verify_shop, **kwargs):
                self.assertEqual(secret, SECRET)
                self.assertEqual(verify_shop(token), {"shop_id":ROW["shop_id"],"app_shop_id":ROW["connection_id"]})
            with patch("stage3e_account_coordinator.stage", side_effect=stage):
                return m.run_once(db,get_secret=lambda:SECRET,root=pathlib.Path(tmp),fetch=fetch)
    def provider(self, *, shop=ROW["shop_id"], appshop=ROW["connection_id"], token_fails=False):
        def fetch(path, args):
            if path == m.GET_TOKEN:
                self.assertEqual(args["app_shop_id"],ROW["connection_id"])
                self.assertEqual(args["app_id"],m.APP_ID)
                if token_fails: raise ValueError("provider permission unavailable")
                return {"errno":0,"data":{"app_id":m.APP_ID,"app_shop_id":appshop,
                        "auth_token":"synthetic-token-123456","token_expiration_time":9999999999}}
            self.assertEqual(path,m.GET_STORE)
            return {"errno":0,"data":{"shop_id":shop,"app_shop_id":appshop,"shop_name":"Rei do Açaí"}}
        return fetch
    def test_verified_and_guarded_write(self):
        db=DB()
        self.assertEqual(self.run_case(db,self.provider()),"prepared")
        writes=[s for s in db.calls if "prepare_reviewed_v2" in s]
        self.assertEqual(len(writes),1)
        self.assertIn(m.uid(ROW["claim"]),writes[0])
        self.assertIn("Rei do Açaí".encode().hex(),writes[0])
        self.assertFalse(any("activate_verified" in s or "prepare_held" in s for s in db.calls))
        self.assertFalse(any(SECRET.decode() in s for s in db.calls))
    def test_no_authorization_or_wrong_shop_never_prepared(self):
        for fetch in (self.provider(token_fails=True),self.provider(shop="900002"),self.provider(appshop="foreign")):
            db=DB()
            self.assertEqual(self.run_case(db,fetch),"unconfirmed")
            self.assertFalse(any("prepare_reviewed_v2" in s for s in db.calls))
            self.assertTrue(any("enrollment_unconfirmed_v2" in s for s in db.calls))
    def test_review_changed_at_commit(self):
        db=DB(deny=True)
        self.assertEqual(self.run_case(db,self.provider()),"unconfirmed")
    def test_idle_and_privacy_block_do_not_read_secret_or_provider(self):
        def forbidden(*args): raise AssertionError("unexpected access")
        for db,expected in [(DB(None),"idle"),(DB(ready=False),"privacy_blocked")]:
            self.assertEqual(m.run_once(db,get_secret=forbidden,root=None,fetch=forbidden),expected)
    def test_empty_sql_queue_is_json_null_for_host_adapter(self):
        # psql prints a blank line for SQL NULL. Database.query requires JSON.
        from types import SimpleNamespace
        def run(args, **kwargs):
            self.assertIn("coalesce(pitacco_private.marketplace_99food_enrollment_claim_v2(),'null'::jsonb)", kwargs["input"])
            return SimpleNamespace(stdout="null\n")
        db=m.Database(run=run)
        self.assertIsNone(db.query(m.CLAIM))
    def test_no_legacy_enrollment(self):
        db=DB({**ROW,"shop_id":m.LEGACY_SHOP})
        self.assertEqual(self.run_case(db,lambda *_:self.fail("legacy requested")),"unconfirmed")
    def test_no_unverified_coordinator_write(self):
        class BadCoordinator:
            def __init__(self,query,*args):self.query=query
            def prepare(self,*args):return self.query(m.PREPARE_PREFIX+"unused))")
        db=DB()
        self.assertEqual(m.run_once(db,get_secret=lambda:SECRET,root=None,enroll=BadCoordinator),"unconfirmed")
        self.assertFalse(any("prepare_reviewed_v2" in s for s in db.calls))
if __name__ == "__main__":
    unittest.main()
