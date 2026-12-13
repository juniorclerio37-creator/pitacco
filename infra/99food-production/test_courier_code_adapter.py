import unittest
from courier_code_adapter import courier_code,CourierCodeAdapter
from test_own_delivery_plan import state,DID,CID,NOW
from test_own_delivery_executor import RID
from test_order_actions import detail
from test_project_order import ORDER

class DB:
    def __init__(self):
        self.calls=[];self.evidence=None;self.allowed=True;self.local=state(500)
    def load_own_code(self,d,a):return self.local
    def recover_own_code(self,d,a):return self.evidence
    def reserve_own(self,*args):self.calls.append(("reserve",args));return RID
    def can_send_own(self,*args):return self.allowed
    def record_own(self,*args):self.calls.append(("record",args));return True
    def reject_own_code(self,*args):self.calls.append(("invalid",args));return True
    def commit_own_code(self,*args):self.calls.append(("commit",args));return True

class Reader:
    def __init__(self,*statuses):self.statuses=list(statuses);self.calls=[]
    def detail(self,oid):self.calls.append(oid);return detail(self.statuses.pop(0))

class Writer:
    def __init__(self,errno=0):self.calls=0;self.errno=errno
    def send(self,path,params):self.calls+=1;return {"errno":self.errno}

class CourierAdapterTests(unittest.TestCase):
    def test_ready_and_disabled(self):
        db=DB();r=Reader();w=Writer()
        self.assertEqual(courier_code(DID,CID,db,r,w)["status"],"disabled")
        self.assertEqual(courier_code(DID,CID,db,r,w,enabled=True)["status"],"ready")
        self.assertEqual(db.calls,[]);self.assertEqual(w.calls,0)
    def test_pin_sql_commit(self):
        db=DB();r=Reader(500,600);w=Writer()
        result=courier_code(DID,CID,db,r,w,enabled=True,code="0123",clock=lambda:NOW)
        self.assertEqual(result["status"],"confirmed")
        self.assertEqual(w.calls,1)
        self.assertIn(("commit",(RID,DID,CID,600,NOW)),db.calls)
        self.assertNotIn("0123",str(db.calls))
    def test_recovery_no_second_post(self):
        db=DB();r=Reader(600);w=Writer()
        db.evidence={"id":RID,"delivery_id":DID,"actor_id":CID,"action":"verify_code",
                     "state":"acknowledged","provider_errno":0,"external_order_id":str(ORDER)}
        self.assertEqual(courier_code(DID,CID,db,r,w,enabled=True,code="0123",clock=lambda:NOW)["status"],"confirmed")
        self.assertEqual(w.calls,0)
        self.assertEqual(db.calls,[("commit",(RID,DID,CID,600,NOW))])
        db.evidence["state"]="uncertain"
        self.assertEqual(courier_code(DID,CID,db,r,w,enabled=True,code="1234")["status"],"review")
        self.assertEqual(w.calls,0)
    def test_gate_denied(self):
        db=DB();db.allowed=False;r=Reader(500);w=Writer()
        self.assertEqual(courier_code(DID,CID,db,r,w,enabled=True,code="0123",clock=lambda:NOW)["status"],"review")
        self.assertEqual(w.calls,0)
    def test_wrong_scope(self):
        db=DB();r=Reader();w=Writer();a=CourierCodeAdapter(db,r,w,DID,CID)
        self.assertIsNone(a.load(RID,CID,"verify_code"))
        self.assertIsNone(a.reserve(DID,RID,"verify_code",500))
        with self.assertRaises(ValueError):a.send(RID,"/v1/order/selfdelivery/verifyDeliveryCode",{"order_id":ORDER,"delivery_code":123})
        self.assertEqual(w.calls,0)

if __name__=="__main__":unittest.main()
