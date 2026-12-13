import unittest
from copy import deepcopy
from own_delivery_plan import plan_own_delivery, confirmation, DISPATCH, TRACK, VERIFY
from test_order_actions import local, detail
from test_project_order import ORDER
from verify_event import APP_SHOP_ID

NOW=1797160000
OID="10000000-0000-4000-8000-000000000001"
DID="10000000-0000-4000-8000-000000000002"
CID="10000000-0000-4000-8000-000000000003"


def state(status=200):
    o=local(status)
    o.update(id=OID,preparation_status="ready")
    d={"id":DID,"store_id":APP_SHOP_ID,"order_id":OID,"courier_id":CID,
       "source":"99food","logistics_provider":"loja","status":"retirada",
       "collected_at":"fixture","arrived_at":"fixture","requires_delivery_code":True}
    c={"id":CID,"store_id":APP_SHOP_ID,"active":True,"fleet_type":"propria",
       "provider_info":{"courier_name":"Synthetic Courier","courier_first_name":"Synthetic",
         "courier_last_name":"Courier","courier_phone_code":"+55","courier_phone":"21000000000"}}
    return {"order":o,"delivery":d,"courier":c,"authorized":True,"admitted":True,
            "custody_confirmed":True,"return_active":False,"departure_confirmed":True,
            "dispatch_confirmed":status!=200,"arrival_confirmed":True,
            "gps_courier_id":CID,"limit_time":{"pickup_time":NOW,"delivery_time":NOW+1200},
            "coordinate":{"latitude":-22.74,"longitude":-43.42,"timestamp":NOW}}


class OwnDeliveryPlanTests(unittest.TestCase):
    def test_dispatch_exact_id(self):
        p=plan_own_delivery(state(),detail(200),"dispatch",now=NOW)
        self.assertEqual(p["path"],DISPATCH)
        self.assertEqual(p["params"]["order_id"],ORDER)
        self.assertEqual(p["delivery_id"],DID)

    def test_no_dispatch_on_ready_400_or_without_departure(self):
        s=state(400)
        with self.assertRaises(ValueError):
            plan_own_delivery(s,detail(400),"dispatch",now=NOW)
        s=state();s["departure_confirmed"]=False
        with self.assertRaises(ValueError):
            plan_own_delivery(s,detail(200),"dispatch",now=NOW)

    def test_tracking_fresh_and_assigned(self):
        s=state(400)
        p=plan_own_delivery(s,detail(400),"track",now=NOW)
        self.assertEqual(p["path"],TRACK)
        s["coordinate"]["timestamp"]=NOW-61
        with self.assertRaises(ValueError):
            plan_own_delivery(s,detail(400),"track",now=NOW)
        s=state(400);s["gps_courier_id"]=OID
        with self.assertRaises(ValueError):
            plan_own_delivery(s,detail(400),"track",now=NOW)

    def test_pin_requires_arrival_and_four_digits(self):
        s=state(500)
        p=plan_own_delivery(s,detail(500),"verify_code",now=NOW,code="0123")
        self.assertEqual(p["path"],VERIFY)
        self.assertEqual(p["params"]["delivery_code"],123)
        for bad in ("123","abcd",1234):
            with self.assertRaises(ValueError):
                plan_own_delivery(s,detail(500),"verify_code",now=NOW,code=bad)
        s["arrival_confirmed"]=False
        with self.assertRaises(ValueError):
            plan_own_delivery(s,detail(500),"verify_code",now=NOW,code="1234")

    def test_ready_400_compatibility_requires_departure(self):
        s=state(400)
        s["dispatch_confirmed"]=False
        with self.assertRaises(ValueError):
            plan_own_delivery(s,detail(500),"verify_code",now=NOW,code="0123")
        s["ready_after_departure"]=True
        self.assertEqual(plan_own_delivery(s,detail(500),"verify_code",now=NOW,code="0123")["path"],VERIFY)
        self.assertEqual(plan_own_delivery(s,detail(500),"track",now=NOW)["path"],TRACK)
        with self.assertRaises(ValueError):
            plan_own_delivery(s,detail(500),"dispatch",now=NOW)

    def test_scope_and_return_rejected(self):
        for key,value in (("authorized",False),("admitted",False),("return_active",True)):
            s=state();s[key]=value
            with self.assertRaises(ValueError):
                plan_own_delivery(s,detail(200),"dispatch",now=NOW)
        s=state();s["order"]["receipt"]["is_test"]=True
        with self.assertRaises(ValueError):
            plan_own_delivery(s,detail(200),"dispatch",now=NOW)
        with self.assertRaises(ValueError):
            plan_own_delivery(state(),detail(200,"platform"),"dispatch",now=NOW)

    def test_completion_only_after_ack_and_official_600(self):
        self.assertEqual(confirmation("verify_code",{"errno":0},detail(600),ORDER),"confirmed")
        self.assertEqual(confirmation("verify_code",{"errno":0},detail(500),ORDER),"review")
        self.assertEqual(confirmation("verify_code",{"errno":12040},detail(500),ORDER),"review")
        self.assertEqual(confirmation("verify_code",None,detail(600),ORDER),"review")
        self.assertEqual(confirmation("dispatch",{"errno":0},detail(400),ORDER),"confirmed")
        self.assertEqual(confirmation("track",{"errno":0},None,ORDER),"acknowledged")


if __name__ == "__main__":
    unittest.main()
