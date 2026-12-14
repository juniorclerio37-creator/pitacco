import copy
import unittest
from one_order_trial import candidate,process_trial
from test_project_order import fixture
from test_operational_admission import make_row,NOW

def sample():
    f=fixture("platform")
    i=f["data"]["order_info"];i["status"]=100;i["pay_time"]=0
    i["price"]["others_fees"]["total_tip_money"]=0
    i["price"]["store_charged_delivery_price"]=400
    i["promotions"]=[{"promo_type":999}]
    return f,make_row(f)
class DB:
    def __init__(self):self.exists=False
    def admission_enabled(self):return True
    def admitted(self,*args):return self.exists
    def admit(self,*args):raise AssertionError("unexpected admission")
class Reader:
    def __init__(self,f):self.f=f;self.reads=0
    def detail(self,oid):self.reads+=1;return copy.deepcopy(self.f)
class OneOrderTrialTests(unittest.TestCase):
    def test_trial_payment_known_finance_not_posted(self):
        f,row=sample();s,p=candidate(row,f,f,now=NOW)
        self.assertIsNone(s["gross"])
        self.assertEqual(s["receipt"]["provider_finance_state"],"unreconciled")
        self.assertEqual(p["payment_patch"]["amount_to_collect"],0)
        self.assertEqual(p["payment_patch"]["provider_platform_store_collection"],20)
    def test_candidate_selects_verified_real_new_order(self):
        f,row=sample();db=DB();reader=Reader(f);calls=[]
        def save(db,s,p):calls.append((s,p));return {"status":"admitted"}
        def legacy(*a,**k):raise AssertionError("legacy called")
        r=process_trial(row,reader,db,legacy,enabled=True,now=lambda:NOW,write=save,window=lambda db:True)
        self.assertEqual(r,{"status":"admitted"});self.assertEqual(len(calls),1);self.assertEqual(reader.reads,2)
    def test_missing_payment_uses_existing_path(self):
        f,row=sample();f["data"]["order_info"]["price"]["shop_paid_money"]=None
        row=make_row(f)
        calls=[]
        r=process_trial(row,Reader(f),DB(),lambda *a,**k:{"status":"admitted"},enabled=True,now=lambda:NOW,
          write=lambda *a:calls.append(a),window=lambda db:True)
        self.assertEqual(r,{"status":"admitted"});self.assertEqual(calls,[])
    def test_unknown_write_never_attempts_second_admission(self):
        f,row=sample()
        def save(*a):raise RuntimeError("unknown")
        def legacy(*a,**k):raise AssertionError("legacy called")
        self.assertEqual(process_trial(row,Reader(f),DB(),legacy,enabled=True,now=lambda:NOW,write=save,window=lambda db:True),{"status":"retry"})
    def test_closed_window_uses_existing_path_without_extra_reads(self):
        f,row=sample();reader=Reader(f)
        self.assertEqual(process_trial(row,reader,DB(),lambda *a,**k:{"status":"admitted"},enabled=True,window=lambda db:False),{"status":"admitted"})
        self.assertEqual(reader.reads,0)
if __name__=="__main__":unittest.main()
