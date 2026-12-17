import unittest
from scoped_external_completion import cycle
from test_multishop_admission import scope
from test_multishop_actions import scoped_detail
from test_project_order import ORDER
from project_order import request_id
from database_adapter import ScopedOperationsDatabase
from test_multishop_database import Transport
from unittest.mock import patch
from contextlib import contextmanager
from multishop_runtime import run_account,parse_instance
from test_multishop_runtime import row

NOW=1797157695
DELIVERY="00000000-0000-4000-8000-000000000077"
class Inbox:
    def __init__(self,s):self.scope=s
    def reserve_native_recovery(self,rows,now,interval,*,lane):
        assert lane=="external_completion" and interval==20
        return rows[0] if rows else None
class DB:
    def __init__(self,s):
        self.scope=s;self.calls=[];self.enabled=True
        self.row=dict(oid=str(ORDER),rid=request_id(ORDER,scope=s),number="12",delivery_id=DELIVERY)
    def admission_enabled(self):return self.enabled
    def external_completion_candidates(self):return [self.row]
    def admitted(self,oid,rid):return rid==request_id(oid,scope=self.scope)
    def operational_lifecycle_identity(self,oid,rid):
        return dict(connection_id=self.scope.connection_id,store_id=self.scope.store_id,number=self.row["number"],mode="loja")
    def reconcile_external_completion(self,*args):
        self.calls.append(args);return "completed"
class Reader:
    def __init__(self,s,rows):self.scope=s;self.rows=iter(rows)
    def detail(self,oid):return next(self.rows)
class CompletionTests(unittest.TestCase):
    def test_three_scopes_and_two_reads(self):
        for i in (1,2,3):
            s=scope(i);db=DB(s);a=scoped_detail(s,600)
            self.assertEqual(cycle(Inbox(s),db,Reader(s,[a,a]),scope=s,clock=lambda:NOW),{"status":"completed"})
            self.assertEqual(db.calls,[(DELIVERY,str(ORDER),request_id(ORDER,scope=s),600,NOW)])
    def test_no_commit_on_conflict_active_or_revoked(self):
        s=scope(2);db=DB(s)
        self.assertEqual(cycle(Inbox(s),db,Reader(s,[scoped_detail(s,600),scoped_detail(s,500)]),scope=s,clock=lambda:NOW),{"status":"review"})
        self.assertEqual(cycle(Inbox(s),db,Reader(s,[scoped_detail(s,400)]),scope=s,clock=lambda:NOW),{"status":"active"})
        with self.assertRaises(ValueError):cycle(Inbox(s),db,Reader(scope(1),[]),scope=s)
        def times():
            yield NOW;yield NOW;yield NOW+26
        clock=iter(times()).__next__;a=scoped_detail(s,600)
        self.assertEqual(cycle(Inbox(s),db,Reader(s,[a,a]),scope=s,clock=clock),{"status":"review"})
        class Revoked(Reader):
            def detail(self,oid):
                result=super().detail(oid);db.enabled=False;return result
        self.assertEqual(cycle(Inbox(s),db,Revoked(s,[a,a]),scope=s,clock=lambda:NOW),{"status":"disabled"})
        self.assertEqual(db.calls,[])
    def test_unreconciled_order_uses_durable_identity(self):
        s=scope(1);db=DB(s);a=scoped_detail(s,600)
        for d in (a["data"],a["data"]["order_info"]):d.pop("price",None)
        self.assertEqual(cycle(Inbox(s),db,Reader(s,[a,a]),scope=s,clock=lambda:NOW),{"status":"completed"})
        self.assertEqual(len(db.calls),1)
    def test_sql_uses_exact_scope_and_no_local_pin_or_payment_write(self):
        s=scope(3);t=Transport();db=ScopedOperationsDatabase(s,t)
        db.external_completion_candidates()
        db.reconcile_external_completion(DELIVERY,ORDER,request_id(ORDER,scope=s),600,NOW)
        for q in t.calls:
            self.assertIn(s.connection_id,q);self.assertIn(s.store_id,q)
            self.assertNotIn("UPDATE public",q)
        self.assertIn("own_delivery_returns",t.calls[0])
        self.assertIn("marketplace_99food_reconcile_external_completion_v2",t.calls[1])
        with self.assertRaises(ValueError):db.reconcile_external_completion(DELIVERY,ORDER,request_id(ORDER,scope=scope(2)),600,NOW)
        with self.assertRaises(ValueError):db.reconcile_external_completion(DELIVERY,ORDER,request_id(ORDER,scope=s),500,NOW)
        self.assertEqual(len(t.calls),2)
    def test_durable_cooldown_isolated_per_scope_and_lane(self):
        import tempfile
        from inbox import Inbox as DiskInbox
        from event_codec import EventCodec
        with tempfile.TemporaryDirectory() as path:
            for i in (1,2,3):
                s=scope(i);db=DB(s);q=DiskInbox(path,scope=s,codec=EventCodec(bytes([i])*32))
                rows=[db.row]
                self.assertEqual(q.reserve_native_recovery(rows,NOW,20,lane="external_completion"),db.row)
                self.assertIsNone(q.reserve_native_recovery(rows,NOW+6,20,lane="external_completion"))
                self.assertEqual(q.reserve_native_recovery(rows,NOW+6,20,lane="external_stage"),db.row)
                q=DiskInbox(path,scope=s,codec=EventCodec(bytes([i])*32))
                self.assertEqual(q.reserve_native_recovery(rows,NOW+20,20,lane="external_completion"),db.row)
    def test_runtime_lane_has_no_writer_and_is_independent(self):
        s=scope(1);db=DB(s);a=scoped_detail(s,600)
        @contextmanager
        def lock(*args):yield True
        @contextmanager
        def token(**kwargs):yield "synthetic"
        self.assertEqual(parse_instance("completion:"+s.connection_id),("completion",s.connection_id))
        with patch("multishop_runtime.ProductionReader",return_value=Reader(s,[a,a])),patch("multishop_runtime.ProductionWriter",side_effect=AssertionError("mutation")):
            self.assertEqual(run_account(s,dict(row(1),actions=False,logistics=False),"completion",db_factory=lambda _:db,lock=lock,token=token,inbox_factory=Inbox),{"status":"completed"})
if __name__=="__main__":unittest.main()
