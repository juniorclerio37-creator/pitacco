import io
import json
import unittest
from provider_writer import ProductionWriter
from provider_reader import ProviderError
from token_reader import read_token
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID
from test_project_order import ORDER

class Response(io.BytesIO):
    status=200
class Opener:
    def __init__(self,fail=False):
        self.calls=[];self.fail=fail
    def open(self,request,timeout):
        self.calls.append((request,timeout))
        if self.fail:raise TimeoutError("synthetic")
        return Response(b'{"errno":0,"data":true}')

class TransportTests(unittest.TestCase):
    def test_exact_integer_and_single_send(self):
        op=Opener()
        w=ProductionWriter(lambda:"synthetic-token",op)
        self.assertEqual(w.send("/v1/order/order/confirm",{"order_id":ORDER})["errno"],0)
        req,timeout=op.calls[0]
        self.assertEqual(req.full_url,"https://openapi.99food.com/v1/order/order/confirm")
        self.assertEqual(req.get_method(),"POST")
        self.assertEqual(json.loads(req.data)["order_id"],ORDER)
        self.assertEqual(len(op.calls),1)
    def test_unsupported_endpoint_not_sent(self):
        op=Opener()
        with self.assertRaises(ValueError):
            ProductionWriter(lambda:"synthetic-token",op).send("/v1/order/order/cancel",{"order_id":ORDER})
        self.assertEqual(op.calls,[])
    def test_cancel_reason_and_exact_integer(self):
        op=Opener()
        w=ProductionWriter(lambda:"synthetic-token",op)
        for params in ({"order_id":ORDER,"reason_id":9999},{"order_id":ORDER,"reason_id":1080}):
            with self.assertRaises(ValueError):w.send("/v1/order/order/cancel",params)
        self.assertEqual(op.calls,[])
        self.assertEqual(w.send("/v1/order/order/cancel",{"order_id":ORDER,"reason_id":1010})["data"],True)
        self.assertEqual(json.loads(op.calls[0][0].data)["reason_id"],1010)
        self.assertEqual(json.loads(op.calls[0][0].data)["order_id"],ORDER)
        self.assertEqual(len(op.calls),1)
    def test_timeout_no_retry(self):
        op=Opener(True)
        with self.assertRaises(ProviderError):
            ProductionWriter(lambda:"synthetic-token",op).send("/v1/order/order/ready",{"order_id":ORDER})
        self.assertEqual(len(op.calls),1)
    def test_own_delivery_transport_opt_in(self):
        from own_delivery_plan import VERIFY, TRACK, DISPATCH, plan_own_delivery
        from test_own_delivery_plan import state, NOW
        from test_order_actions import detail
        op=Opener()
        disabled=ProductionWriter(lambda:"synthetic-token",op)
        with self.assertRaises(ValueError):
            disabled.send(VERIFY,{"order_id":ORDER,"delivery_code":123})
        w=ProductionWriter(lambda:"synthetic-token",op,own_delivery_enabled=True,clock=lambda:NOW)
        for action,status,path in (("dispatch",200,DISPATCH),("track",400,TRACK),("verify_code",500,VERIFY)):
            plan=plan_own_delivery(state(status),detail(status),action,now=NOW,code="0123")
            self.assertEqual(w.send(path,plan["params"])["errno"],0)
            self.assertEqual(json.loads(op.calls[-1][0].data)["order_id"],ORDER)
        self.assertEqual(json.loads(op.calls[-1][0].data)["delivery_code"],123)
        self.assertEqual(len(op.calls),3)
        for code in (True,-1,10000,"1234"):
            with self.assertRaises(ValueError):
                w.send(VERIFY,{"order_id":ORDER,"delivery_code":code})
        self.assertEqual(len(op.calls),3)
    def test_token_scope_and_expiration(self):
        d={"app_id":APP_ID,"app_shop_id":APP_SHOP_ID,"shop_id":SHOP_ID,"expiry":1000,"token":"synthetic-token"}
        load=lambda:json.dumps(d).encode()
        self.assertEqual(read_token(now=lambda:100,load=load),"synthetic-token")
        with self.assertRaises(ValueError):read_token(now=lambda:980,load=load)
        d["shop_id"]="123"
        with self.assertRaises(ValueError):read_token(now=lambda:100,load=load)

if __name__=="__main__":
    unittest.main()
