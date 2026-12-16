import unittest
from test_multishop_admission import scope,detail
from test_project_order import ORDER
from project_order import request_id
from scoped_preparation_recovery import cycle

J="20000000-0000-4000-8000-000000000003"

class Inbox:
    def __init__(self,s):self.scope=s
    def reserve_native_recovery(self,rows,now,interval,*,lane):
        assert lane=="preparation"
        return rows[0] if rows else None

class DB:
    def __init__(self,s,action):
        self.scope=s;self.commits=[]
        self.rows=[dict(id=J,action=action,oid=str(ORDER),rid=request_id(ORDER,scope=s),logistics="loja",number="12")]
    def acknowledged_preparation_candidates(self):return self.rows
    def admitted(self,oid,rid):return rid==request_id(oid,scope=self.scope)
    def commit(self,*args):self.commits.append(args);return True

class Reader:
    def __init__(self,s,statuses):self.scope=s;self.statuses=iter(statuses);self.calls=0
    def detail(self,oid):
        self.calls+=1
        r=detail(self.scope);r["data"]["order_info"]["status"]=next(self.statuses)
        return r

class PreparationRecoveryTests(unittest.TestCase):
    def test_all_accounts_recover_positive_ack_without_send(self):
        for i in (1,2,3):
            for action,status in (("confirm",200),("ready",200),("ready",400),("ready",500)):
                s=scope(i);db=DB(s,action);reader=Reader(s,(status,status))
                self.assertEqual(cycle(Inbox(s),db,reader,scope=s,clock=lambda:1797157695),{"status":"confirmed","provider_status":status})
                self.assertEqual(db.commits,[(J,status)])
                self.assertEqual(reader.calls,2)
    def test_changed_state_or_terminal_never_commit(self):
        s=scope(1)
        for statuses in ((200,400),(600,600)):
            db=DB(s,"ready")
            self.assertEqual(cycle(Inbox(s),db,Reader(s,statuses),scope=s,clock=lambda:1797157695)["status"],"review")
            self.assertEqual(db.commits,[])
    def test_wrong_request_and_missing_ack_never_commit(self):
        s=scope(2);db=DB(s,"confirm");reader=Reader(s,(200,200))
        db.rows[0]["rid"]=request_id(ORDER,scope=scope(3))
        with self.assertRaises(ValueError):cycle(Inbox(s),db,reader,scope=s)
        db.rows=[]
        self.assertEqual(cycle(Inbox(s),db,reader,scope=s),{"status":"empty"})
        self.assertEqual(reader.calls,0);self.assertEqual(db.commits,[])
