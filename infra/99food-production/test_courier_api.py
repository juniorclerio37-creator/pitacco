import unittest,json
from courier_api import handle,verify_actor,AUTH_URL,SESSION_URL,AUTH_HOST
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
    def test_malformed_inputs(self):
        for body in [{"delivery_id":DID,"code":123},{"delivery_id":DID,"code":"12345"},{"delivery_id":"invalid","operation":"status"}]:
            self.assertEqual(self.run_api(body)[0],400)
    def test_pin_never_sent_response_preserved(self):
        result=handle(json.dumps({"delivery_id":DID,"code":"0123"}).encode(),"bearer","key",None,None,None,
                      enabled=True,auth=lambda *_:CID,resolve=lambda *_:{"status":"not_sent"})
        self.assertEqual(result,(200,{"status":"not_sent"}))

    def test_local_gateway_checks_user_and_session(self):
        class Response:
            status=200
            def __init__(self,body):self.body=body
            def __enter__(self):return self
            def __exit__(self,*args):pass
            def read(self,n):return self.body
        class Opener:
            def __init__(self,ready):self.ready=ready;self.calls=[]
            def open(self,request,timeout):
                self.calls.append((request.full_url,request.get_header("Host"),request.get_method()))
                return Response(json.dumps({"id":CID}).encode() if len(self.calls)==1 else self.ready)
        for ready,expected in ((b"true",CID),(b"false",None)):
            opener=Opener(ready)
            self.assertEqual(verify_actor("Bearer "+"a"*25,"b"*25,opener),expected)
            self.assertEqual(opener.calls,[(AUTH_URL,AUTH_HOST,"GET"),(SESSION_URL,AUTH_HOST,"POST")])
            self.assertTrue(AUTH_URL.startswith("http://127.0.0.1:8000/"))

if __name__=="__main__":unittest.main()

