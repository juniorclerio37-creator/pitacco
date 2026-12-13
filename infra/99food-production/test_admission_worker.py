import unittest
from admission_worker import process_new_order
from test_pitacco_receipt import simple
from test_plan_event import row
from test_project_order import ORDER
from verify_event import APP_SHOP_ID

class Reader:
    def __init__(self,responses):
        self.responses=iter(responses)
        self.calls=0
    def detail(self,oid):
        self.calls+=1
        assert oid==str(ORDER)
        return next(self.responses)

class AdmissionWorkerTest(unittest.TestCase):
    def setUp(self):
        self.row=row("orderNew")
        self.row["provider_timestamp"]=1797157691
        self.calls=[]
        self.now=lambda:1797157695
    def admit(self,*args):
        self.calls.append(args)
        return {"status":"admitted"}
    def run_worker(self,reader,enabled=True):
        return process_new_order(self.row,reader,self.admit,enabled=enabled,now=self.now)
    def test_default_disabled(self):
        reader=Reader([])
        self.assertEqual(self.run_worker(reader,False),{"status":"disabled"})
        self.assertEqual(reader.calls,0)
        self.assertEqual(self.calls,[])
    def test_fresh_detail_and_exact_admission(self):
        reader=Reader([simple(),simple()])
        self.assertEqual(self.run_worker(reader),{"status":"admitted"})
        self.assertEqual(reader.calls,2)
        self.assertEqual(len(self.calls),1)
        self.assertEqual(self.calls[0][0],APP_SHOP_ID)
        self.assertEqual(self.calls[0][4]["amount_to_collect"],34.5)
    def test_changed_detail_never_admits(self):
        changed=simple()
        changed["data"]["order_info"]["status"]=200
        self.assertEqual(self.run_worker(Reader([simple(),changed]))["status"],"review")
        self.assertEqual(self.calls,[])
    def test_old_event_never_queries(self):
        self.now=lambda:1797158000
        reader=Reader([])
        self.assertEqual(self.run_worker(reader),{"status":"expired"})
        self.assertEqual(reader.calls,0)
    def test_already_accepted_never_admits(self):
        accepted=simple()
        accepted["data"]["order_info"]["status"]=200
        self.assertEqual(self.run_worker(Reader([accepted]))["status"],"review")
        self.assertEqual(self.calls,[])

if __name__=="__main__":
    unittest.main()
