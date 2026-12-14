import copy
import unittest
from test_project_order import fixture
from test_operational_admission import make_row,NOW
from direct_intake import process_direct_order

class Reader:
    def __init__(self,detail):self.value=detail;self.reads=0
    def detail(self,oid):self.reads+=1;return copy.deepcopy(self.value)
class DB:
    def __init__(self,enabled=True):self.enabled=enabled;self.calls=[];self.exists=False
    def admission_enabled(self):return True
    def operational_admission_enabled(self):return self.enabled
    def admitted(self,oid,request):return self.exists
    def admit(self,*args):raise AssertionError("unexpected legacy write")
    def admit_operational(self,*args):self.calls.append(args);return {"status":"admitted"}

def legacy_review(*args,**kwargs):return {"status":"review"}
def legacy_admitted(*args,**kwargs):return {"status":"admitted"}
def legacy_error(*args,**kwargs):raise RuntimeError("uncertain")
class DirectIntakeTests(unittest.TestCase):
    def run_order(self,detail,db,legacy=legacy_review,row=None,enabled=True):
        reader=Reader(detail)
        out=process_direct_order(row or make_row(detail),reader,db,legacy,enabled=enabled,now=lambda:NOW)
        return out,reader
    def test_unknown_payment_and_promotions_admit_via_operational_path(self):
        f=fixture()
        f["data"]["order_info"]["pay_channel"]=98765
        f["data"]["order_info"]["price"]=None
        f["data"]["order_info"]["promotions"]=None
        db=DB()
        out,reader=self.run_order(f,db)
        self.assertEqual(out["status"],"admitted")
        self.assertEqual(reader.reads,2)
        self.assertEqual(len(db.calls),1)
        r=db.calls[0][-1]
        self.assertEqual(r["provider_finance_state"],"unreconciled")
        self.assertIsNone(r["total"])
        self.assertIsNone(r["amount_to_collect"])
        self.assertEqual(r["provider_recovery_observed_epoch"],NOW)
    def test_normal_admission_is_not_repeated(self):
        db=DB()
        out,reader=self.run_order(fixture(),db,legacy_admitted)
        self.assertEqual(out["status"],"admitted")
        self.assertEqual(reader.reads,0)
        self.assertEqual(db.calls,[])
    def test_already_admitted_does_not_reinsert(self):
        db=DB();db.exists=True
        out,reader=self.run_order(fixture(),db)
        self.assertEqual(out["status"],"duplicate")
        self.assertEqual(reader.reads,0)
        self.assertEqual(db.calls,[])
    def test_uncertain_commit_never_falls_back(self):
        db=DB()
        out,reader=self.run_order(fixture(),db,legacy_error)
        self.assertEqual(out["status"],"retry")
        self.assertEqual(reader.reads,0)
        self.assertEqual(db.calls,[])
    def test_unprovisioned_rpc_automatically_retries(self):
        db=DB(enabled=False)
        out,_=self.run_order(fixture(),db)
        self.assertEqual(out,{"status":"retry","reason":"operational_rpc_unavailable"})
        self.assertEqual(db.calls,[])
    def test_terminal_and_invalid_scope_never_admit(self):
        f=fixture();row=make_row(f)
        f["data"]["order_info"]["status"]=600
        db=DB()
        out,_=self.run_order(f,db,row=row)
        self.assertEqual(out["status"],"retry")
        self.assertEqual(db.calls,[])
        f=fixture();row=make_row(f);row["body_sha256"]="0"*64
        out,_=self.run_order(f,db,row=row)
        self.assertEqual(out["status"],"retry")
        self.assertEqual(db.calls,[])
    def test_value_error_after_legacy_write_never_falls_back(self):
        db=DB()
        db.admit=lambda *args: (_ for _ in ()).throw(ValueError("write_unconfirmed"))
        def attempted(row,reader,admit,**kwargs):
            admit()
        out,reader=self.run_order(fixture(),db,attempted)
        self.assertEqual(out["reason"],"legacy_write_unconfirmed")
        self.assertEqual(reader.reads,0)
        self.assertEqual(db.calls,[])
    def test_legacy_observation_reused(self):
        def reviewed(row,reader,admit,**kwargs):
            reader.detail(row["order_id"])
            return {"status":"review"}
        db=DB()
        out,reader=self.run_order(fixture(),db,reviewed)
        self.assertEqual(out["status"],"admitted")
        self.assertEqual(reader.reads,2)
        self.assertEqual(len(db.calls),1)
    def test_disabled_fallback_does_not_call_provider(self):
        out,reader=self.run_order(fixture(),DB(enabled=False))
        self.assertEqual(out["reason"],"operational_rpc_unavailable")
        self.assertEqual(reader.reads,0)
if __name__=="__main__":unittest.main()

