import copy
import unittest
from test_project_order import fixture
from test_operational_admission import make_row,NOW
from verified_admission_retry import admission_with_verified_retry

class Reader:
    def __init__(self,values):self.values=iter(values);self.reads=0
    def detail(self,oid):self.reads+=1;return copy.deepcopy(next(self.values))

def legacy(row,reader,admit,**kwargs):
    a=reader.detail(row["order_id"]);b=reader.detail(row["order_id"])
    x=a["data"]["order_info"];y=b["data"]["order_info"]
    if x!=y or x["price"]["delivery_price"] is None or x["status"] not in (100,200):
        return {"status":"review"}
    return admit(x["status"])

class VerifiedRetryTests(unittest.TestCase):
    def run_case(self,values,original=None,fn=legacy):
        reader=Reader(values);calls=[]
        def admit(*args):
            calls.append(args)
            return {"status":"admitted"}
        result=admission_with_verified_retry(fn,make_row(original or fixture()),reader,admit,enabled=True,now=lambda:NOW)
        return result,reader.reads,calls
    def test_transition_100_to_200_retries_once(self):
        f=fixture();g=copy.deepcopy(f);g["data"]["order_info"]["status"]=100
        self.assertEqual(self.run_case([g,f,f,f]),({"status":"admitted"},4,[(200,)]))
    def test_missing_freight_preserved_under_legacy_validator(self):
        f=fixture();g=copy.deepcopy(f);g["data"]["order_info"]["price"]["delivery_price"]=None
        self.assertEqual(self.run_case([g,g,g,g],f),({"status":"admitted"},4,[(200,)]))
    def test_normal_admission_unchanged(self):
        f=fixture()
        self.assertEqual(self.run_case([f,f]),({"status":"admitted"},2,[(200,)]))
    def test_terminal_never_reopened(self):
        f=fixture();g=copy.deepcopy(f);g["data"]["order_info"]["status"]=600
        self.assertEqual(self.run_case([g,g]),({"status":"review"},2,[]))
    def test_no_retry_after_database_attempt(self):
        f=fixture()
        def uncertain(row,reader,admit,**kwargs):
            reader.detail(row["order_id"]);admit(200)
            return {"status":"review"}
        self.assertEqual(self.run_case([f],fn=uncertain),({"status":"review"},1,[(200,)]))
    def test_database_error_propagates(self):
        f=fixture();reader=Reader([f,f])
        def fail(*args):raise RuntimeError("database_unconfirmed")
        with self.assertRaises(RuntimeError):
            admission_with_verified_retry(legacy,make_row(f),reader,fail,enabled=True,now=lambda:NOW)
        self.assertEqual(reader.reads,2)
if __name__=="__main__":unittest.main()
