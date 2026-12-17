import unittest
from multishop_auto_activation import activate,CANDIDATES
from test_multishop_runtime import row

class DB:
    def __init__(self,rows,privacy=True):
        self.rows=rows;self.privacy=privacy;self.writes=[]
    def admission_privacy_ready(self):return self.privacy
    def query(self,q):
        if q==CANDIDATES:return self.rows
        self.writes.append(q)
        return {"status":"activated"}

def r(i):
    return {k:v for k,v in row(i).items() if k in {"store_id","connection_id","app_id","app_shop_id","shop_id"}}

class Auto(unittest.TestCase):
    def test_three_exact_accounts(self):
        db=DB([r(i) for i in (1,2,3)])
        self.assertEqual(activate(db,verify=lambda s:True,clock=lambda:123)["activated"],3)
        for i in (1,2,3):
            sql=next(q for q in db.writes if r(i)["connection_id"] in q)
            self.assertIn(r(i)["shop_id"].encode().hex(),sql)
    def test_unconfirmed_never_activated(self):
        db=DB([r(1),r(2),r(3)])
        result=activate(db,verify=lambda s:s.connection_id!=r(2)["connection_id"])
        self.assertEqual(result["activated"],2)
        self.assertEqual(result["unavailable"],1)
        self.assertFalse(any(r(2)["connection_id"] in x for x in db.writes))
    def test_privacy_or_empty(self):
        for db in (DB([r(1)],False),DB([])):
            self.assertEqual(activate(db,verify=lambda s: self.fail("unexpected verification"))["activated"],0)
            self.assertEqual(db.writes,[])
    def test_duplicate_registry_rejected(self):
        db=DB([r(1),r(1)])
        with self.assertRaises(ValueError):activate(db,verify=lambda s:True)
        self.assertEqual(db.writes,[])
if __name__=="__main__":unittest.main()
