import unittest
from contextlib import contextmanager
from token_renewal import renew
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID
NOW=1800000000

class Adapter:
    def __init__(self):
        self.expiry=NOW+300;self.intent=None;self.last=None
        self.gets=0;self.refreshes=0;self.commits=0;self.next_exp=self.expiry
        self.shop=SHOP_ID;self.app=APP_ID;self.timeout=False
    @contextmanager
    def lease(self):yield True
    def inspect(self):return {"expiry":self.expiry}
    def pending(self):return self.intent
    def reserve_get(self,now,interval):
        if self.last is not None and now-self.last<interval:return False
        self.last=now;return True
    def get(self):
        self.gets+=1
        return {"errno":0,"data":{"app_id":self.app,"app_shop_id":APP_SHOP_ID,
            "auth_token":"dummy-token","token_expiration_time":self.next_exp}}
    def reserve_refresh(self,expiry,now):
        if self.intent:return False
        self.intent={"expiry":expiry,"started":now};return True
    def refresh(self):
        self.refreshes+=1
        if self.timeout:raise TimeoutError()
        return {"errno":0,"data":True}
    def verify_shop(self,token):return self.shop
    def commit(self,token,expiry,intent):
        self.commits+=1;self.expiry=expiry;self.intent=None;return True

def run(a,now=NOW):return renew(a,enabled=True,clock=lambda:now)

class RenewalTests(unittest.TestCase):
    def test_disabled_and_current(self):
        a=Adapter();a.expiry=NOW+3600
        self.assertEqual(renew(a)["status"],"disabled")
        self.assertEqual(run(a)["status"],"current")
        self.assertEqual(a.gets,0)
    def test_newer_token_no_refresh(self):
        a=Adapter();a.next_exp=NOW+3600
        self.assertEqual(run(a)["status"],"renewed")
        self.assertEqual(a.refreshes,0)
    def test_one_refresh_get_only(self):
        a=Adapter()
        self.assertEqual(run(a)["status"],"settling")
        self.assertEqual(run(a,NOW+50)["status"],"settling")
        self.assertEqual(run(a,NOW+125)["status"],"awaiting_new_token")
        self.assertEqual(run(a,NOW+126)["status"],"cooldown")
        a.next_exp=NOW+3600
        self.assertEqual(run(a,NOW+156)["status"],"renewed")
        self.assertEqual(a.refreshes,1);self.assertIsNone(a.intent)
    def test_timeout_never_repeats(self):
        a=Adapter();a.timeout=True
        self.assertEqual(run(a)["status"],"review")
        self.assertIsNotNone(a.intent)
        a.next_exp=NOW+3600
        self.assertEqual(run(a,NOW+125)["status"],"renewed")
        self.assertEqual(a.refreshes,1)
    def test_wrong_scope_and_regression(self):
        for kind in ("app","shop","expiry"):
            a=Adapter();a.next_exp=NOW+3600
            if kind=="app":a.app="1"
            if kind=="shop":a.shop="1"
            if kind=="expiry":a.next_exp=NOW+100
            self.assertEqual(run(a)["status"],"review")
            self.assertEqual(a.refreshes,0);self.assertEqual(a.commits,0)
if __name__=="__main__":unittest.main()
