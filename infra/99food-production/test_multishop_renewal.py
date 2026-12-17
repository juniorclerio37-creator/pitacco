import json
import unittest
from shop_scope import LEGACY_SCOPE
from test_multishop_admission import scope
from test_token_renewal import Adapter,NOW
from token_reader import read_token,credential_location
from token_renewal import renew
from token_renewal_host import HostRenewal

class ScopedAdapter(Adapter):
    def __init__(self,s):
        super().__init__()
        self.scope=s;self.app=s.app_id;self.shop=s.shop_id
    def get(self):
        response=super().get()
        response["data"]["app_shop_id"]=self.scope.app_shop_id
        return response

class ScopedRenewalTest(unittest.TestCase):
    def test_independent_renewal_and_no_cross_scope(self):
        a,b=ScopedAdapter(scope(1)),ScopedAdapter(scope(2))
        a.next_exp=b.next_exp=NOW+3600
        self.assertEqual(renew(a,scope=b.scope,enabled=True,clock=lambda:NOW)["status"],"review")
        self.assertEqual(a.gets,0)
        for adapter in (a,b):
            self.assertEqual(renew(adapter,scope=adapter.scope,enabled=True,clock=lambda:NOW)["status"],"renewed")
            self.assertEqual(adapter.commits,1)
        self.assertNotEqual(credential_location(a.scope),credential_location(b.scope))
        self.assertNotEqual(credential_location(a.scope),credential_location(LEGACY_SCOPE))
    def test_token_cache_exact_scope_and_expiry(self):
        a,b=scope(1),scope(2)
        raw=lambda:json.dumps(dict(app_id=a.app_id,app_shop_id=a.app_shop_id,shop_id=a.shop_id,token="synthetic",expiry=NOW+3600))
        self.assertEqual(read_token(scope=a,load=raw,now=lambda:NOW),"synthetic")
        with self.assertRaises(ValueError):read_token(scope=b,load=raw,now=lambda:NOW)
        with self.assertRaises(ValueError):read_token(scope=a,load=raw,now=lambda:NOW+3600)
    def test_timeout_intent_is_independent(self):
        a,b=ScopedAdapter(scope(1)),ScopedAdapter(scope(2))
        a.timeout=True
        self.assertEqual(renew(a,scope=a.scope,enabled=True,clock=lambda:NOW)["status"],"review")
        self.assertIsNotNone(a.intent)
        self.assertIsNone(b.intent)
        b.next_exp=NOW+3600
        self.assertEqual(renew(b,scope=b.scope,enabled=True,clock=lambda:NOW)["status"],"renewed")
        self.assertEqual(a.refreshes,1)
        self.assertEqual(b.refreshes,0)
    def test_host_adapter_refuses_primary_root_for_secondary(self):
        a,b=scope(1),scope(2)
        with self.assertRaises(ValueError):HostRenewal(root=credential_location(LEGACY_SCOPE)[0],scope=a)
        self.assertNotEqual(HostRenewal(scope=a).intent,HostRenewal(scope=b).intent)
