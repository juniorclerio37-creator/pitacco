import unittest,json
from courier_api import handle,verify_actor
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

class LocalAuthTests(unittest.TestCase):
    class Reply:
        status=200
        def __init__(self,body):self.body=body
        def __enter__(self):return self
        def __exit__(self,*args):pass
        def read(self,n):return self.body
    def test_local_auth_and_session_are_both_required(self):
        for session,expected in ((b"true",CID),(b"false",None)):
            calls=[]
            class Opener:
                def open(inner,request,timeout):
                    calls.append(request)
                    return LocalAuthTests.Reply(json.dumps({"id":CID}).encode() if len(calls)==1 else session)
            self.assertEqual(verify_actor("Bearer "+"a"*30,"b"*30,Opener()),expected)
            self.assertEqual([q.full_url for q in calls],[
                "http://127.0.0.1:8000/auth/v1/user",
                "http://127.0.0.1:8000/rest/v1/rpc/pitacco_courier_session_ready"])
            self.assertTrue(all(q.get_header("Authorization")=="Bearer "+"a"*30 and q.get_header("Host")=="api.pitacco.com.br" for q in calls))
    def test_invalid_bearer_never_contacts_gateway(self):
        class Opener:
            def open(self,*args,**kwargs):raise AssertionError("must not contact gateway")
        self.assertIsNone(verify_actor("Bearer invalid","b"*30,Opener()))
