import unittest
from action_worker import cycle
from test_order_actions import local,detail

class DB:
    def __init__(self,enabled=True,job=True):
        self.enabled=enabled;self.calls=[];self.job=job;self.reserved=False
    def preflight(self):return {"enabled":self.enabled,"orders_blocked":"false","plan_access":"ready"}
    def next_action(self,exclude=()):
        self.calls.append("next")
        if self.job and not self.reserved and 'job' not in exclude:
            return {"id":"job","action":"confirm","automatic":False,"local":local()}
    def defer_preflight(self,id):self.calls.append(("defer",id));return True
    def enqueue_auto(self):self.calls.append("auto")
    def can_send(self,id,reserved):
        self.calls.append(("auth",reserved));return self.reserved==reserved
    def reserve(self,id):
        self.calls.append("reserve");self.reserved=True;return True
    def record(self,id,state,errno):self.calls.append(state);return True
    def commit(self,id,status):self.calls.append(("commit",status));return True

class Reader:
    def __init__(self):self.calls=0
    def detail(self,oid):
        self.calls+=1
        return detail(100 if self.calls==1 else 200)
class Writer:
    def __init__(self,fail=False):self.calls=0;self.fail=fail
    def send(self,*args):
        self.calls+=1
        if self.fail:raise TimeoutError()
        return {"errno":0,"data":True}

class WorkerTests(unittest.TestCase):
    def test_check_never_consumes(self):
        db=DB();r=Reader();w=Writer()
        self.assertEqual(cycle(db,r,w)["status"],"checked")
        self.assertEqual((db.calls,r.calls,w.calls),([],0,0))
    def test_disabled_never_consumes(self):
        db=DB(False);r=Reader();w=Writer()
        self.assertEqual(cycle(db,r,w,enabled=True)["status"],"disabled")
        self.assertEqual((db.calls,r.calls,w.calls),([],0,0))
    def test_reserve_before_send_and_commit(self):
        db=DB();r=Reader();w=Writer()
        self.assertEqual(cycle(db,r,w,enabled=True)["status"],"confirmed")
        self.assertEqual(w.calls,1)
        self.assertEqual(r.calls,2)
        self.assertLess(db.calls.index("reserve"),db.calls.index(("auth",True)))
        self.assertLess(db.calls.index("acknowledged"),db.calls.index(("commit",200)))
    def test_uncertainty_does_not_repeat(self):
        db=DB();r=Reader();w=Writer(True)
        self.assertEqual(cycle(db,r,w,enabled=True)["status"],"review")
        self.assertEqual(cycle(db,r,w,enabled=True)["status"],"empty")
        self.assertEqual(w.calls,1)
    def test_stale_job_does_not_starve_new_confirmation(self):
        class Queue(DB):
            def next_action(self,exclude=()):
                self.calls.append("next")
                if not self.reserved:
                    if "old" not in exclude:
                        return {"id":"old","action":"confirm","automatic":False,"local":local()}
                    return {"id":"new","action":"confirm","automatic":False,"local":local()}
        class Official(Reader):
            def detail(self,oid):
                self.calls+=1
                return detail(100 if self.calls==2 else 200)
        db=Queue();r=Official();w=Writer()
        self.assertEqual(cycle(db,r,w,enabled=True)["status"],"confirmed")
        self.assertEqual(w.calls,1)
        self.assertEqual(db.calls[0],"auto")
        self.assertEqual(r.calls,3)
        self.assertIn(("defer","old"),db.calls)
    def test_preflight_error_does_not_block_other_jobs(self):
        class Queue(DB):
            def next_action(self,exclude=()):
                if self.reserved:return None
                return {"id":"new" if "old" in exclude else "old","action":"confirm","automatic":False,"local":local()}
        class Official(Reader):
            def detail(self,oid):
                self.calls+=1
                if self.calls==1:raise TimeoutError()
                return detail(100 if self.calls==2 else 200)
        db=Queue();r=Official();w=Writer()
        self.assertEqual(cycle(db,r,w,enabled=True)["status"],"confirmed")
        self.assertIn(("defer","old"),db.calls)
        self.assertEqual(w.calls,1)
    def test_empty_tries_existing_auto_policy(self):
        db=DB(job=False)
        self.assertEqual(cycle(db,Reader(),Writer(),enabled=True)["status"],"empty")
        self.assertEqual(db.calls,["auto","next"])

if __name__=="__main__":
    unittest.main()
