import unittest
from order_actions import execute, plan_action
from project_order import project, request_id
from test_project_order import fixture, ORDER
from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID

def detail(status,mode="own"):
    f=fixture(mode)
    f["data"]["order_info"]["status"]=status
    return f

def local(status=100,mode="loja"):
    return {"source":"99food","store_id":APP_SHOP_ID,"request_id":request_id(ORDER),
            "status":"pending" if status==100 else "accepted","preparation_status":"preparing",
            "receipt":{"external_order_id":str(ORDER),"environment":"production",
             "provider_app_id":APP_ID,"provider_shop_id":SHOP_ID,"provider_app_shop_id":APP_SHOP_ID,
             "is_test":False,"test":False,"provider_sandbox":False,"logistics":mode,"provider_status":status}}

class Adapter:
    def __init__(self,responses,ack=None,timeout=False):
        self.responses=iter(responses);self.calls=[];self.ack=ack or {"errno":0,"data":True}
        self.timeout=timeout;self.reserved=False;self.allowed=True
    def authorize(self,*args): return self.allowed
    def detail(self,oid): self.calls.append("detail");return next(self.responses)
    def reserve(self,*args):
        self.calls.append("reserve")
        if self.reserved:return None
        self.reserved=True;return "reservation"
    def send(self,path,params):
        self.calls.append(("send",path,params))
        if self.timeout:raise TimeoutError()
        return self.ack
    def record(self,reservation,state,errno):self.calls.append(state);return True
    def commit(self,reservation,local,status,transition):
        self.calls.append(("commit",transition));return True

class ActionTests(unittest.TestCase):
    def test_disabled(self):
        a=Adapter([])
        self.assertEqual(execute(local(),"confirm",a),{"status":"disabled"})
        self.assertEqual(a.calls,[])
    def test_accept_exact_id_and_reservation(self):
        a=Adapter([detail(100),detail(200)])
        self.assertEqual(execute(local(),"confirm",a,enabled=True)["status"],"confirmed")
        self.assertEqual(a.calls[:3],["detail","reserve",("send","/v1/order/order/confirm",{"order_id":ORDER})])
    def test_ready_400_and_200_do_not_infer_departure(self):
        for status in (200,400):
            a=Adapter([detail(200),detail(status)])
            self.assertEqual(execute(local(200),"ready",a,enabled=True)["status"],"confirmed")
            self.assertTrue(a.calls[-1][1]["preserve_courier_custody"])
    def test_timeout_not_resent(self):
        a=Adapter([detail(100),detail(100)],timeout=True)
        self.assertEqual(execute(local(),"confirm",a,enabled=True)["status"],"review")
        self.assertEqual(execute(local(),"confirm",a,enabled=True)["status"],"review")
        self.assertEqual(sum(isinstance(x,tuple) and x[0]=="send" for x in a.calls),1)
    def test_partner_ready(self):
        a=Adapter([detail(200,"platform"),detail(200,"platform")])
        self.assertEqual(execute(local(200,"marketplace"),"ready",a,enabled=True)["status"],"confirmed")
    def test_reason_restricted(self):
        p=project(detail(200,"platform"),ORDER)
        for reason in (1060,1071,1072,1080):
            with self.assertRaises(ValueError):plan_action(p,"cancel",reason)
    def test_cancel_preserves_custody(self):
        a=Adapter([detail(200),detail(921)])
        self.assertEqual(execute(local(200),"cancel",a,enabled=True,reason_id=1010)["status"],"confirmed")
        self.assertTrue(a.calls[-1][1]["refund_review_required"])
    def test_sandbox_rejected(self):
        o=local();o["receipt"]["is_test"]=True
        with self.assertRaises(ValueError):execute(o,"confirm",Adapter([]),enabled=True)

if __name__=="__main__":
    unittest.main()
