import unittest
from scoped_external_stage import cycle
from test_multishop_admission import scope
from test_multishop_actions import scoped_detail
from test_project_order import ORDER
from project_order import request_id

class Inbox:
    def __init__(self,s):self.scope=s
    def reserve_native_recovery(self,rows,now,interval,*,lane):
        assert lane=="external_stage"
        return rows[0] if rows else None

class DB:
    def __init__(self,s):
        self.scope=s;self.calls=[]
        self.row=dict(oid=str(ORDER),rid=request_id(ORDER,scope=s),number="12",logistics="loja")
    def external_stage_candidates(self):return [self.row]
    def admitted(self,oid,rid):return rid==request_id(oid,scope=self.scope)
    def operational_lifecycle_identity(self,oid,rid):
        return dict(connection_id=self.scope.connection_id,store_id=self.scope.store_id,number=self.row["number"],mode=self.row["logistics"])
    def reconcile_external_stage(self,*args):
        self.calls.append(args);return "advance_confirm"

class Reader:
    def __init__(self,s,rows):self.scope=s;self.rows=iter(rows)
    def detail(self,oid):return next(self.rows)

class ExternalStageTests(unittest.TestCase):
    def test_all_accounts_confirm_only_after_two_matching_reads(self):
        for i in (1,2,3):
            s=scope(i);db=DB(s);a=scoped_detail(s,200)
            self.assertEqual(cycle(Inbox(s),db,Reader(s,[a,a]),scope=s,clock=lambda:1797157695)["status"],"advance_confirm")
            self.assertEqual(db.calls,[(str(ORDER),request_id(ORDER,scope=s),200,1797157695)])
    def test_changed_status_or_wrong_scope_never_commits(self):
        s=scope(1);db=DB(s)
        self.assertEqual(cycle(Inbox(s),db,Reader(s,[scoped_detail(s,200),scoped_detail(s,400)]),scope=s,clock=lambda:1797157695)["status"],"review")
        with self.assertRaises(ValueError):
            cycle(Inbox(s),db,Reader(scope(2),[]),scope=s)
        self.assertEqual(db.calls,[])
    def test_unreconciled_admitted_order_can_recover(self):
        s=scope(2);db=DB(s);a=scoped_detail(s,200)
        for d in (a["data"],a["data"]["order_info"]):d.pop("price",None)
        self.assertEqual(cycle(Inbox(s),db,Reader(s,[a,a]),scope=s,clock=lambda:1797157695)["status"],"advance_confirm")
        self.assertEqual(len(db.calls),1)
