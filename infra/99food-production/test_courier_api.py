import unittest,json
from courier_api import handle
from test_courier_code_adapter import DB,Reader,Writer
from test_own_delivery_plan import DID,CID
class ApiTests(unittest.TestCase):
    def run_api(self,body,actor=CID,enabled=True,db=None,r=None,w=None):
        return handle(json.dumps(body).encode(),"bearer","key",db or DB(),r or Reader(),w or Writer(),
                      enabled=enabled,auth=lambda *args:actor)
    def test_disabled(self):
        self.assertEqual(self.run_api({"delivery_id":DID,"operation":"status"},enabled=False),(503,{"status":"disabled"}))
    def test_no_actor_from_body(self):
        self.assertEqual(self.run_api({"delivery_id":DID,"code":"0123","actor_id":CID})[0],400)
        self.assertEqual(self.run_api({"delivery_id":DID,"code":"0123"},actor=None)[0],401)
    def test_status_ready(self):
        self.assertEqual(self.run_api({"delivery_id":DID,"operation":"status"}),(200,{"status":"ready"}))
    def test_no_wrong_delivery(self):
        d=DB();d.local=None;w=Writer()
        self.assertEqual(self.run_api({"delivery_id":DID,"code":"0123"},db=d,w=w),(403,{"status":"denied"}))
        self.assertEqual(w.calls,0)
    def test_pin_busy_reports_not_sent(self):
        d=DB();d.reserve_own=lambda *args:None
        w=Writer()
        self.assertEqual(self.run_api({"delivery_id":DID,"code":"0123"},db=d,r=Reader(500),w=w),(200,{"status":"not_sent"}))
        self.assertEqual(w.calls,0)
    def test_malformed_inputs(self):
        for body in [{"delivery_id":DID,"code":123},{"delivery_id":DID,"code":"12345"},{"delivery_id":"invalid","operation":"status"}]:
            self.assertEqual(self.run_api(body)[0],400)
if __name__=="__main__":unittest.main()
