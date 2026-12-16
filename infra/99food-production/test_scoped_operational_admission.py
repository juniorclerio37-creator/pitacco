import copy
import unittest
from test_multishop_admission import scope,detail,event
from scoped_operational_admission import process
from project_order import request_id
from test_project_order import ORDER
from shop_scope import LEGACY_SCOPE

class Reader:
    def __init__(self,s,*rows):self.scope=s;self.rows=list(rows);self.calls=0
    def detail(self,oid):
        self.calls+=1;return copy.deepcopy(self.rows.pop(0))

class OperationalAdmissionTest(unittest.TestCase):
    def test_three_accounts_recover_accepted_missing_money(self):
        seen=[]
        for i in (1,2,3):
            s=scope(i);d=detail(s);o=d["data"]["order_info"];o["status"]=200
            del o["price"]
            def admit(store,req,digest,ts,r):
                self.assertEqual(req,request_id(ORDER,scope=s))
                self.assertEqual(r["provider_shop_id"],s.shop_id)
                self.assertEqual(r["provider_recovery_observed_epoch"],1797158500)
                self.assertEqual(r["payment_status"],"unknown")
                self.assertNotIn("total",r);self.assertNotIn("amount_to_collect",r)
                seen.append(req);return {"status":"admitted"}
            self.assertEqual(process(event(s),Reader(s,d,d),admit,scope=s,now=lambda:1797158500),{"status":"admitted"})
        self.assertEqual(len(set(seen)),3)
    def test_terminal_or_stale_new_never_imported(self):
        s=scope(1);d=detail(s);fail=lambda *_:self.fail("unexpected admission")
        self.assertEqual(process(event(s),Reader(s,d),fail,scope=s,now=lambda:1797158500)["status"],"expired")
        d["data"]["order_info"]["status"]=600
        self.assertEqual(process(event(s),Reader(s,d),fail,scope=s,now=lambda:1797157695)["status"],"review")
    def test_wrong_shop_changed_detail_and_expired_window(self):
        s=scope(1);d=detail(s);fail=lambda *_:self.fail("unexpected admission")
        with self.assertRaises(ValueError):process(event(s),Reader(s,detail(scope(2))),fail,scope=s,now=lambda:1797157695)
        b=copy.deepcopy(d);b["data"]["order_info"]["order_items"][0]["name"]="Changed"
        self.assertEqual(process(event(s),Reader(s,d,b),fail,scope=s,now=lambda:1797157695)["status"],"review")
        reader=Reader(s)
        self.assertEqual(process(event(s),reader,fail,scope=s,now=lambda:1797245000)["status"],"expired")
        self.assertEqual(reader.calls,0)
    def test_fresh_operational_admission_unknown_finance(self):
        s=scope(2);d=detail(s);d["data"]["order_info"]["price"]={}
        result=process(event(s),Reader(s,d,d),lambda *_:{"status":"admitted"},scope=s,now=lambda:1797157695)
        self.assertEqual(result["status"],"admitted")
