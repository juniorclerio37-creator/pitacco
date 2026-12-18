import fcntl
import os
import pathlib
import stat
import threading
import time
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
        if sql == m.ELIGIBLE:
            return self.row is not None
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
class TestHostConcurrency(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        self.legacy = self.root / ".enrollment.lock"
        self.auto = self.root / ".auto-enrollment.lock"
        self.legacy.touch(mode=0o600)
        # Test with genuine kernel flock on a local private directory. The
        # production check requires root; adapt only the owner for CI.
        def private(path, mode, directory=False):
            info = path.lstat()
            self.assertEqual(info.st_uid, os.geteuid())
            self.assertEqual(stat.S_IMODE(info.st_mode), mode)
            self.assertTrue(stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode))
        p = patch.object(m, "check_private", side_effect=private)
        p.start()
        self.addCleanup(p.stop)

    def cycle(self, db, fetch=None, wait=0):
        def forbidden(*args):
            self.fail("unexpected provider access")
        return m.host_cycle(db, root=self.root, get_secret=lambda: SECRET,
                            fetch=fetch or forbidden, wait_seconds=wait)

    def assert_available(self, path, mode=fcntl.LOCK_EX):
        with path.open("rb") as lock:
            fcntl.flock(lock, mode | fcntl.LOCK_NB)

    def assert_busy(self, path, mode=fcntl.LOCK_EX):
        with path.open("rb") as lock:
            with self.assertRaises(BlockingIOError):
                fcntl.flock(lock, mode | fcntl.LOCK_NB)

    def test_idle_even_with_legacy_reader(self):
        with self.legacy.open("rb") as reader:
            fcntl.flock(reader, fcntl.LOCK_SH)
            db = DB(None)
            self.assertEqual(self.cycle(db), "idle")
            self.assertEqual(db.calls, [m.ELIGIBLE])
            self.assertEqual(self.cycle(DB(ready=False)), "privacy_blocked")
        self.assert_available(self.legacy)
        self.assert_available(self.auto)

    def test_pending_reader_contention_does_not_claim(self):
        with self.legacy.open("rb") as reader:
            fcntl.flock(reader, fcntl.LOCK_SH)
            db = DB()
            self.assertEqual(self.cycle(db), "busy")
            self.assertEqual(db.calls, [m.ELIGIBLE])
            self.assertFalse((self.root / "last-auth-get").exists())

    def test_auto_lock_serializes_without_legacy_lock(self):
        self.auto.touch(mode=0o600)
        with self.auto.open("rb") as other:
            fcntl.flock(other, fcntl.LOCK_EX)
            db = DB()
            self.assertEqual(self.cycle(db), "busy")
            self.assertEqual(db.calls, [])
            self.assert_available(self.legacy)

    def test_cooldown_does_not_claim(self):
        gate = self.root / "last-auth-get"
        gate.write_text(str(time.time()))
        gate.chmod(0o600)
        db = DB()
        self.assertEqual(self.cycle(db), "cooldown")
        self.assertEqual(db.calls, [m.ELIGIBLE])
        self.assert_available(self.legacy)
        self.assert_available(self.auto)

    def test_actual_auth_only_retains_legacy_lock_until_token_response(self):
        original = TestEnrollment().provider()
        seen = []
        db = DB()
        def provider(path, args):
            seen.append(path)
            self.assert_busy(self.auto)
            if path == m.GET_TOKEN:
                self.assert_busy(self.legacy, fcntl.LOCK_SH)
                self.assertTrue((self.root / "last-auth-get").is_file())
            else:
                self.assert_available(self.legacy)
            return original(path, args)
        def stage(root, account, secret, token, expiry, verify_shop, **kwargs):
            self.assert_available(self.legacy)
            self.assert_busy(self.auto)
            self.assertEqual(verify_shop(token)["shop_id"], ROW["shop_id"])
        with patch("stage3e_account_coordinator.stage", side_effect=stage):
            self.assertEqual(self.cycle(db, provider), "prepared")
        self.assertEqual(seen, [m.GET_TOKEN, m.GET_STORE])
        self.assert_available(self.legacy)
        self.assert_available(self.auto)

    def test_failed_auth_releases_locks_and_keeps_throttle(self):
        def failure(path, args):
            self.assert_busy(self.legacy, fcntl.LOCK_SH)
            raise RuntimeError("synthetic provider failure")
        db = DB()
        self.assertEqual(self.cycle(db, failure), "unconfirmed")
        self.assertTrue((self.root / "last-auth-get").is_file())
        self.assertTrue(any("enrollment_unconfirmed_v2" in sql for sql in db.calls))
        self.assert_available(self.legacy)
        self.assert_available(self.auto)

    def test_bounded_retry_waits_for_reader_without_claiming_early(self):
        db = DB()
        with self.legacy.open("rb") as reader:
            fcntl.flock(reader, fcntl.LOCK_SH)
            timer = threading.Timer(0.15, lambda: fcntl.flock(reader, fcntl.LOCK_UN))
            timer.start()
            try:
                # Provider fails safely: reaching it proves retry got the lock.
                self.assertEqual(self.cycle(db, lambda *_: (_ for _ in ()).throw(ValueError("synthetic")), wait=1), "unconfirmed")
            finally:
                timer.cancel()
                timer.join()
        self.assertIn(m.CLAIM, db.calls)
        self.assert_available(self.legacy)

if __name__ == "__main__":
    unittest.main()

