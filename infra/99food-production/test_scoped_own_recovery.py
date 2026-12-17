import unittest
from test_multishop_admission import scope,detail
from test_project_order import ORDER
from scoped_own_recovery import cycle

D="20000000-0000-4000-8000-000000000001"
A="20000000-0000-4000-8000-000000000002"
J="20000000-0000-4000-8000-000000000003"

class Inbox:
    def __init__(self,s):self.scope=s;self.calls=[]
    def reserve_native_recovery(self,rows,now,interval,*,lane):
        self.calls.append((interval,lane))
        return rows[0] if rows else None

class DB:
    def __init__(self,s):
        self.scope=s;self.commits=[]
        self.evidence=dict(id=J,delivery_id=D,actor_id=A,state="acknowledged",action="verify_code",
                           provider_errno=0,external_order_id=str(ORDER),connection_id=s.connection_id,store_id=s.store_id)
    def acknowledged_own_candidates(self):return [dict(oid=str(ORDER),delivery_id=D,actor_id=A)]
    def recover_own_code(self,d,a):return self.evidence
    def commit_own_code(self,*args):self.commits.append(args);return True

class Reader:
    def __init__(self,s,status=600):self.scope=s;self.calls=[];self.status=status
    def detail(self,oid):
        self.calls.append(oid)
        r=detail(self.scope);r["data"]["order_info"]["status"]=self.status
        return r

class OwnRecoveryTests(unittest.TestCase):
    def test_acknowledged_pin_recovers_all_three_accounts(self):
        for i in (1,2,3):
            s=scope(i);db=DB(s);inbox=Inbox(s);reader=Reader(s)
            self.assertEqual(cycle(inbox,db,reader,scope=s,clock=lambda:1797157695),{"status":"confirmed","provider_status":600})
            self.assertEqual(db.commits,[(J,D,A,600,1797157695)])
            self.assertEqual(reader.calls,[str(ORDER)])
            self.assertEqual(inbox.calls,[(60,"own_code")])
    def test_uncertain_pin_never_replayed_or_completed(self):
        s=scope(1);db=DB(s);reader=Reader(s)
        db.evidence["state"]="uncertain"
        self.assertEqual(cycle(Inbox(s),db,reader,scope=s)["status"],"review")
        self.assertEqual(reader.calls,[]);self.assertEqual(db.commits,[])
    def test_wrong_account_and_unfinished_provider_never_commit(self):
        s=scope(2);db=DB(s);reader=Reader(s)
        db.evidence["connection_id"]=scope(3).connection_id
        self.assertEqual(cycle(Inbox(s),db,reader,scope=s)["status"],"blocked")
        self.assertEqual(reader.calls,[])
        db=DB(s);reader=Reader(s,400)
        self.assertEqual(cycle(Inbox(s),db,reader,scope=s)["status"],"review")
        self.assertEqual(db.commits,[])
