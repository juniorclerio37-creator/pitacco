import unittest
from own_delivery_executor import execute_own_delivery, recover_own_delivery
from test_own_delivery_plan import state, DID, CID, NOW
from test_order_actions import detail

RID="10000000-0000-4000-8000-000000000004"

class Adapter:
    def __init__(self,status=200,after=400,errno=0,timeout=False):
        self.state=state(status)
        self.responses=[detail(status),detail(after)]
        self.errno=errno;self.timeout=timeout;self.reserved=False
        self.calls=[];self.allowed=True;self.commits=True
    def load(self,*args):return self.state
    def detail(self,oid):
        self.calls.append("get")
        return self.responses.pop(0)
    def reserve(self,*args):
        self.calls.append(("reserve",args))
        if self.reserved:return None
        self.reserved=True;return RID
    def can_send(self,*args):return self.allowed
    def send(self,*args):
        self.calls.append("post")
        if self.timeout:raise TimeoutError()
        return {"errno":self.errno}
    def record(self,*args):self.calls.append(args);return True
    def reject_invalid_code(self,*args):self.calls.append("invalid");return True
    def commit(self,*args):self.calls.append("commit");return self.commits
    def commit_track(self,*args):self.calls.append("track");return self.commits

def run(a,action="dispatch",**kwargs):
    return execute_own_delivery(DID,CID,action,a,enabled=True,clock=lambda:NOW,**kwargs)

class ExecutorTests(unittest.TestCase):
    def test_disabled(self):
        a=Adapter()
        self.assertEqual(execute_own_delivery(DID,CID,"dispatch",a),{"status":"disabled"})
        self.assertEqual(a.calls,[])
    def test_dispatch_single_send(self):
        a=Adapter()
        self.assertEqual(run(a),{"status":"confirmed","provider_status":400})
        self.assertEqual(a.calls.count("post"),1)
        self.assertIn("commit",a.calls)
    def test_timeout_never_resends(self):
        a=Adapter(timeout=True)
        self.assertEqual(run(a)["status"],"review")
        a.responses=[detail(200)]
        self.assertEqual(run(a)["status"],"review")
        self.assertEqual(a.calls.count("post"),1)
        self.assertNotIn("commit",a.calls)
    def test_unreserved_pin_never_sent_on_all_accounts(self):
        from test_multishop_admission import scope
        from project_order import request_id
        from test_project_order import ORDER
        for i in (1,2,3):
            s=scope(i);a=Adapter(500,600);a.scope=s
            for node in ("order","delivery","courier"):a.state[node]["store_id"]=s.store_id
            o=a.state["order"];o["request_id"]=request_id(ORDER,scope=s)
            o["receipt"].update(marketplace_connection_id=s.connection_id, provider_app_id=s.app_id,
                                provider_app_shop_id=s.app_shop_id,provider_shop_id=s.shop_id)
            for response in a.responses:
                response["data"]["order_info"]["shop"]={"shop_id":s.shop_id,"app_shop_id":s.app_shop_id}
            a.reserved=True
            self.assertEqual(run(a,"verify_code",code="0123",scope=s),{"status":"not_sent"})
            self.assertNotIn("post",a.calls)
            self.assertNotIn("0123",str(a.calls))
    def test_gate_revoked(self):
        a=Adapter();a.allowed=False
        self.assertEqual(run(a)["status"],"review")
        self.assertNotIn("post",a.calls)
    def test_pin_invalid_only_with_unchanged_state(self):
        a=Adapter(500,500,12040)
        self.assertEqual(run(a,"verify_code",code="0123")["status"],"invalid_code")
        self.assertNotIn("0123",str(a.calls))
        b=Adapter(500,600,12040)
        self.assertEqual(run(b,"verify_code",code="0123")["status"],"review")
        self.assertNotIn("invalid",b.calls)
    def test_pin_positive_needs_600(self):
        for after,want in ((500,"review"),(600,"confirmed")):
            a=Adapter(500,after)
            self.assertEqual(run(a,"verify_code",code="1234")["status"],want)
            self.assertIn((RID,"acknowledged",0),a.calls)
            self.assertEqual("commit" in a.calls,after==600)
    def test_gps_not_delivery_completion(self):
        a=Adapter(400,400)
        self.assertEqual(run(a,"track"),{"status":"acknowledged"})
        self.assertIn("track",a.calls)
        self.assertNotIn("commit",a.calls)
        self.assertEqual(a.calls.count("get"),1)

    def test_recovery_get_only(self):
        a=Adapter(500,600)
        a.responses=[detail(600)]
        from test_project_order import ORDER
        proof={"id":RID,"action":"verify_code","state":"acknowledged","provider_errno":0,
               "delivery_id":DID,"actor_id":CID,"external_order_id":str(ORDER)}
        a.recovery_context=lambda *args: proof
        self.assertEqual(recover_own_delivery(DID,CID,a,enabled=True,clock=lambda:NOW),
                         {"status":"confirmed","provider_status":600})
        self.assertEqual(a.calls,["get","commit"])
        a.calls.clear()
        proof["state"]="uncertain"
        self.assertEqual(recover_own_delivery(DID,CID,a,enabled=True,clock=lambda:NOW),{"status":"review"})
        self.assertEqual(a.calls,[])
        proof["state"]="committed";proof["proof_confirmed"]=True
        self.assertEqual(recover_own_delivery(DID,CID,a,enabled=True,clock=lambda:NOW)["status"],"confirmed")
        self.assertEqual(a.calls,[])

if __name__=="__main__":
    unittest.main()

