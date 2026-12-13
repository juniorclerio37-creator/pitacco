import http.client
import json
import tempfile
import threading
import unittest
from pathlib import Path
from receiver import Receiver,PATH
from inbox import Inbox
from event_codec import EventCodec
from test_verify_event import fixture,encoded,sign,SECRET
KEY="a"*64

class ReceiverTests(unittest.TestCase):
    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup)
        self.inbox=Inbox(Path(t.name),codec=EventCodec(b'k'*32))
        self.raw=encoded(fixture())
        self.server=Receiver(("127.0.0.1",0),self.inbox,SECRET,KEY,enabled=True)
        self.thread=threading.Thread(target=self.server.serve_forever,kwargs={"poll_interval":0.01},daemon=True)
        self.thread.start()
        self.addCleanup(self.stop)
    def stop(self):
        self.server.shutdown();self.server.server_close();self.thread.join(2)
    def post(self,raw=None,signature=None,key=KEY,path=PATH):
        raw=self.raw if raw is None else raw
        c=http.client.HTTPConnection("127.0.0.1",self.server.server_port,timeout=3)
        try:
            c.request("POST",path,body=raw,headers={"didi-header-sign":sign(raw) if signature is None else signature,"X-Pitacco-Production-Relay":key})
            response=c.getresponse()
            return response.status,json.loads(response.read())
        finally:c.close()
    def test_ack_only_after_durable_record(self):
        self.assertEqual(self.post(),(200,{"errno":0,"errmsg":"ok"}))
        self.assertEqual(self.inbox.counts()["pending"],1)
        self.assertEqual(self.post()[0],200)
        self.assertEqual(self.inbox.counts()["pending"],1)
    def test_invalid_auth_and_wrong_scope(self):
        self.assertEqual(self.post(key="b"*64)[0],403)
        self.assertEqual(self.post(signature="0"*32)[0],403)
        self.assertEqual(self.post(raw=encoded(fixture(app_shop_id="10001")))[0],403)
        self.assertEqual(self.inbox.counts()["pending"],0)
    def test_cutover_rejects_old_events_and_allows_multiple_new(self):
        self.server.cutover=1797160000
        old=encoded(fixture(timestamp=1797159999))
        self.assertEqual(self.post(raw=old)[0],409)
        self.assertEqual(self.inbox.counts()["pending"],0)
        for ts in (1797160000,1797160001,1797160002):
            self.assertEqual(self.post(raw=encoded(fixture(timestamp=ts)))[0],200)
        self.assertEqual(self.inbox.counts()["pending"],3)

    def test_disabled(self):
        self.server.enabled=False
        self.assertEqual(self.post()[0],503)
        self.assertEqual(self.inbox.counts()["pending"],0)
    def test_storage_failure_never_acks(self):
        def fail(*args):raise RuntimeError("fixture")
        self.inbox.record=fail
        self.assertEqual(self.post()[0],503)
    def test_other_path(self):
        self.assertEqual(self.post(path="/99food/sandbox")[0],404)
        self.assertEqual(self.inbox.counts()["pending"],0)

    def test_public_path_still_requires_native_signature_and_scope(self):
        self.server.signed_public=True
        self.assertEqual(self.post(key="",signature="0"*32)[0],403)
        self.assertEqual(self.post(key="",raw=encoded(fixture(app_shop_id="10001")))[0],403)
        self.assertEqual(self.inbox.counts()["pending"],0)
        self.assertEqual(self.post(key="")[0],200)
        self.assertEqual(self.inbox.counts()["pending"],1)
    def test_public_path_disabled_never_persists(self):
        self.server.signed_public=True
        self.server.enabled=False
        self.assertEqual(self.post(key="")[0],503)
        self.assertEqual(self.inbox.counts()["pending"],0)

if __name__=="__main__":
    unittest.main()
