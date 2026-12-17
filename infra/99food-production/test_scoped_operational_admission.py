import copy
import hashlib
import json
import unittest
from test_multishop_admission import scope,detail,event as trigger_event
from scoped_operational_admission import process
from project_order import request_id
from test_project_order import ORDER
from shop_scope import LEGACY_SCOPE

def event(s):
    row=trigger_event(s)
    e=json.loads(row["payload"])
    e["data"]=copy.deepcopy(detail(s)["data"])
    e["data"]["order_id"]=ORDER
    e["data"]["order_info"]["status"]=100
    raw=json.dumps(e).encode()
    row.update(payload=raw,body_sha256=hashlib.sha256(raw).hexdigest())
    return row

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
                self.assertIsNone(r["total"]);self.assertIsNone(r["amount_to_collect"])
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


    def test_original_content_conflict_never_admits(self):
        s=scope(1);d=detail(s)
        d["data"]["order_info"]["order_items"][0]["name"]="Changed in both reads"
        result=process(event(s),Reader(s,d,d),lambda *_:self.fail("changed original admitted"),scope=s,now=lambda:1797157695)
        self.assertEqual(result["reason"],"original_content_conflict")
    def test_missing_or_changed_item_prices_do_not_invent_money(self):
        for i in (1,2,3):
            s=scope(i);a=detail(s);b=copy.deepcopy(a)
            a["data"]["order_info"]["order_items"][0].pop("sku_price")
            b["data"]["order_info"]["order_items"][0]["total_price"]=999
            def admit(store,req,dg,ts,r):
                self.assertIsNone(r["items"][0]["unit_price"])
                self.assertIsNone(r["items"][0]["total"])
                self.assertEqual(r["total"],34.5)
                return {"status":"admitted"}
            self.assertEqual(process(event(s),Reader(s,a,b),admit,scope=s,now=lambda:1797157695)["status"],"admitted")

    def test_missing_or_conflicting_optional_contact_does_not_block(self):
        for i in (1,2,3):
            s=scope(i);a=detail(s);b=copy.deepcopy(a)
            a["data"]["order_info"]["receive_address"]={"formatted_address":"A","phone":"21999999999"}
            b["data"]["order_info"]["receive_address"]={"formatted_address":"B","phone":"21988888888"}
            def admit(store,req,dg,ts,r):
                self.assertNotIn("address",r)
                self.assertNotIn("provider_dispatch",r)
                self.assertNotIn("customer_phone",r)
                self.assertIsNone(r["amount_to_collect"])
                return {"status":"admitted"}
            self.assertEqual(process(event(s),Reader(s,a,b),admit,scope=s,now=lambda:1797157695)["status"],"admitted")

    def test_stable_amounts_explicit_without_authorizing_payment(self):
        for i in (1,2,3):
            s=scope(i);a=detail(s);b=copy.deepcopy(a)
            row=event(s);e=json.loads(row["payload"])
            for d in (e["data"],a["data"],b["data"]):
                d["order_info"]["price"].update(order_price=1234,items_discount=200,
                    delivery_price=300,delivery_discount=100,real_pay_price=1234)
                d["order_info"]["pay_channel"]=153
            b["data"]["order_info"]["price"]["real_pay_price"]=1235
            raw=json.dumps(e).encode()
            row.update(payload=raw,body_sha256=hashlib.sha256(raw).hexdigest())
            def admit(store,req,dg,ts,r):
                self.assertEqual(r["subtotal"],12.34)
                self.assertEqual(r["discount"],2)
                self.assertEqual(r["delivery_fee_customer"],3)
                self.assertEqual(r["delivery_fee_discount"],1)
                self.assertIsNone(r["total"])
                self.assertEqual(r["provider_pay_channel"],153)
                self.assertEqual(r["payment_status"],"unknown")
                self.assertIsNone(r["amount_to_collect"])
                self.assertTrue(r["provider_payment_review"])
                return {"status":"admitted"}
            self.assertEqual(process(row,Reader(s,a,b),admit,scope=s,now=lambda:1797157695)["status"],"admitted")

    def test_stable_contact_only_own_gps_and_real_phone(self):
        s=scope(1);a=detail(s);b=copy.deepcopy(a)
        addr={"formatted_address":"Rua Teste","phone":"21999999999",
              "poi_lat":-22.75,"poi_lng":-43.43,"coordinate_type":"wgs84"}
        for response in (a,b):
            response["data"]["order_info"]["receive_address"]=copy.deepcopy(addr)
        def admit(store,req,dg,ts,r):
            self.assertEqual(r["address"],"Rua Teste")
            self.assertEqual(r["provider_dispatch"],{"latitude":-22.75,"longitude":-43.43})
            self.assertEqual(r["customer_phone"],"+5521999999999")
            self.assertIsNone(r["amount_to_collect"])
            return {"status":"admitted"}
        self.assertEqual(process(event(s),Reader(s,a,b),admit,scope=s,now=lambda:1797157695)["status"],"admitted")
