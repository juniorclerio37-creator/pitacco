import unittest
from logistics_worker import cycle
from test_courier_code_adapter import DB,Reader,Writer
from test_own_delivery_plan import DID,CID,NOW,state
from test_own_delivery_executor import RID

class LogisticsDB(DB):
    def __init__(self,action):
        super().__init__()
        self.job={"delivery_id":DID,"actor_id":CID,"action":action}
        self.local=state(200 if action=="dispatch" else 400)
        self.local["courier"].update(name="Fixture Courier",phone="+55 (21) 90000-0000")
    def next_own_logistics(self):return self.job
    def load_own_logistics(self,d,a,action):return self.local
    def commit_own_dispatch(self,*args):self.calls.append(("dispatch",args));return True
    def commit_own_track(self,*args):self.calls.append(("track",args));return True

class WorkerTests(unittest.TestCase):
    def test_disabled(self):
        self.assertEqual(cycle(None,None,None),{"status":"disabled"})
    def test_dispatch_uses_persisted_identity(self):
        db=LogisticsDB("dispatch");reader=Reader(200,400);writer=Writer()
        self.assertEqual(cycle(db,reader,writer,enabled=True,clock=lambda:NOW)["status"],"confirmed")
        self.assertEqual(writer.calls,1)
        self.assertIn(("dispatch",(RID,DID,CID,400,NOW)),db.calls)
    def test_no_guessed_eta(self):
        db=LogisticsDB("dispatch");db.local["limit_time"]["delivery_time"]=None
        writer=Writer()
        self.assertEqual(cycle(db,Reader(200),writer,enabled=True,clock=lambda:NOW)["status"],"review")
        self.assertEqual(writer.calls,0)
    def test_gps_not_completion(self):
        db=LogisticsDB("track");writer=Writer()
        self.assertEqual(cycle(db,Reader(400),writer,enabled=True,clock=lambda:NOW)["status"],"acknowledged")
        self.assertIn(("track",(RID,)),db.calls)
        self.assertEqual(writer.calls,1)
    def test_old_gps_not_sent(self):
        db=LogisticsDB("track");db.local["coordinate"]["timestamp"]=NOW-61
        writer=Writer()
        self.assertEqual(cycle(db,Reader(400),writer,enabled=True,clock=lambda:NOW)["status"],"review")
        self.assertEqual(writer.calls,0)

if __name__=="__main__":unittest.main()
