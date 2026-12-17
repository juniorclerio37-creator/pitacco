import json
import unittest
from authorization_invite_worker import run

ROW={"connection_id":"10000000-0000-4000-8000-000000000001","claim":"20000000-0000-4000-8000-000000000001"}
class DB:
    def __init__(self,row=ROW,result="t"):
        self.row=row;self.result=result;self.calls=[]
    def __call__(self,sql):
        self.calls.append(sql)
        return json.dumps(self.row) if len(self.calls)==1 else self.result
class WorkerTest(unittest.TestCase):
    def test_idle_no_provider(self):
        self.assertEqual(run(DB(None),lambda: self.fail("unexpected call")),"IDLE")
    def test_delivery_only_to_claim(self):
        db=DB();link="https://merchant.99app.com/pt-BR/manager/app-authorize?private=fixture"
        self.assertEqual(run(db,lambda:(link,1797500000)),"INVITE_DELIVERED")
        self.assertIn(ROW["connection_id"],db.calls[1]);self.assertIn(ROW["claim"],db.calls[1])
        self.assertIn(link.encode().hex(),db.calls[1]);self.assertNotIn(link,db.calls[1])
    def test_provider_failure_has_no_url(self):
        db=DB()
        def fail():raise ValueError("secret error")
        self.assertEqual(run(db,fail),"PROVIDER_UNCONFIRMED")
        self.assertTrue(db.calls[1].endswith("NULL,NULL);"))
        self.assertNotIn("secret",db.calls[1])
    def test_superseded(self):
        self.assertEqual(run(DB(result="f"),lambda:("fixture",1797500000)),"SUPERSEDED")
    def test_bad_claim_does_not_call_provider(self):
        with self.assertRaises(ValueError):
            run(DB({"connection_id":"bad","claim":"bad"}),lambda:self.fail("unexpected call"))
