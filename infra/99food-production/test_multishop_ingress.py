import hashlib
import json
import os
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch
from http.client import HTTPConnection
from event_codec import EventCodec
from inbox import Inbox, InboxUnavailable
from multishop_ingress import ScopedIngress, IngressServer, IngressClient
from multishop_receiver_host import build_inbox
from receiver import Receiver,PATH
from test_multishop_runtime import row
from test_multishop_admission import scope,event
from verify_event import InvalidEvent,APP_ID,APP_SHOP_ID

class DB:
    def __init__(self,rows):self.rows=rows;self.calls=0
    def query(self,_):self.calls+=1;return self.rows

class TestIngress(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name)
        self.rows=[row(i) for i in (1,2,3)]
        self.db=DB(self.rows)
        self.manifest={"enabled":True,"version":1,"accounts":self.rows}
        self.keys={scope(i).connection_id:bytes([i])*32 for i in (1,2,3)}
        self.secret=lambda s:("synthetic-secret-"+s.connection_id).encode()
        self.queue=lambda s:Inbox(self.root,codec=EventCodec(self.keys[s.connection_id]),scope=s)
        self.router=ScopedIngress(lambda:self.manifest,self.db,self.secret,self.queue)
    def signed(self,i):
        s=scope(i);raw=event(s)["payload"]
        return raw,hashlib.md5(raw+self.secret(s)).hexdigest()
    def broker(self,uid=None):
        p=self.root/"socket";p.mkdir(mode=0o750)
        p.chmod(0o750)
        try:server=IngressServer(p/"ingress.sock",self.router,os.geteuid() if uid is None else uid)
        except PermissionError:
            if os.environ.get("PITACCO_REQUIRE_INGRESS_SOCKET_TESTS")=="true":raise
            self.skipTest("local sockets restricted by execution environment")
        thread=threading.Thread(target=server.serve_forever,daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        return IngressClient(p/"ingress.sock")
    def test_three_accounts_dynamic_without_restart_and_exact_duplicate(self):
        client=self.broker()
        self.manifest=dict(self.manifest,accounts=self.rows[:1])
        self.assertTrue(client.record(*self.signed(1))["recorded"])
        with self.assertRaises(InboxUnavailable):client.record(*self.signed(2))
        self.manifest=dict(self.manifest,accounts=self.rows)
        for i in (1,2,3):
            self.assertTrue(client.record(*self.signed(i))["recorded"])
            self.assertEqual(self.queue(scope(i)).counts()["pending"],1)
        self.db.rows=self.rows[:2]
        with self.assertRaises(InvalidEvent):client.record(*self.signed(3))
        self.assertEqual(self.queue(scope(3)).counts()["pending"],1)
    def test_router_direct_dynamic_and_revocation(self):
        self.manifest=dict(self.manifest,accounts=self.rows[:1])
        self.assertTrue(self.router.record(*self.signed(1))["recorded"])
        with self.assertRaises(InboxUnavailable):self.router.record(*self.signed(2))
        self.manifest=dict(self.manifest,accounts=self.rows)
        for i in (1,2,3):
            self.assertTrue(self.router.record(*self.signed(i))["recorded"])
            self.assertEqual(self.queue(scope(i)).counts()["pending"],1)
        self.db.rows=self.rows[:2]
        with self.assertRaises(InvalidEvent):self.router.record(*self.signed(3))
        self.assertEqual(self.queue(scope(3)).counts()["pending"],1)
    def test_wrong_peer_denied(self):
        client=self.broker(os.geteuid()+1)
        with self.assertRaises((OSError,InboxUnavailable)):client.record(*self.signed(1))
        self.assertEqual(self.db.calls,0)
    def test_signature_checked_before_sql(self):
        raw,_=self.signed(1)
        with self.assertRaises(InvalidEvent):self.router.record(raw,"0"*32)
        self.assertEqual(self.db.calls,0)
    def test_primary_never_calls_broker(self):
        class Legacy:
            codec=object()
            def record(self,*args):return {"recorded":True,"legacy":True}
        class Broken:
            def record(self,*args):raise OSError("offline")
        with patch.dict(os.environ,{"PITACCO_99FOOD_MULTISHOP_RECEIVER_ENABLED":"true","PITACCO_99FOOD_MULTISHOP_DYNAMIC_INGRESS":"true"}):
            hybrid=build_inbox(Legacy(),self.root,self.root,ingress=Broken())
        raw=json.dumps({"app_id":APP_ID,"app_shop_id":APP_SHOP_ID,"data":{}}).encode()
        self.assertTrue(hybrid.record(raw,"ignored",b"secret")["legacy"])
        with self.assertRaises(OSError):hybrid.record(*self.signed(1),b"legacy")
    def test_http_ack_only_after_broker_durable_commit(self):
        client=self.broker()
        legacy=Inbox(self.root,codec=EventCodec(b'l'*32))
        with patch.dict(os.environ,{"PITACCO_99FOOD_MULTISHOP_RECEIVER_ENABLED":"true","PITACCO_99FOOD_MULTISHOP_DYNAMIC_INGRESS":"true"}):
            hybrid=build_inbox(legacy,self.root,self.root,ingress=client)
        server=Receiver(("127.0.0.1",0),hybrid,b"legacy-secret","a"*64,enabled=True,signed_public=True,cutover=1797157690)
        thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
        self.addCleanup(server.server_close);self.addCleanup(server.shutdown)
        def post(raw,sig):
            conn=HTTPConnection("127.0.0.1",server.server_port,timeout=5)
            try:
                conn.request("POST",PATH,raw,{"didi-header-sign":sig})
                resp=conn.getresponse();resp.read();return resp.status
            finally:conn.close()
        raw,sig=self.signed(1)
        self.assertEqual(post(raw,"0"*32),403)
        self.assertEqual(post(raw,sig),200)
        self.assertEqual(self.queue(scope(1)).counts()["pending"],1)
        self.assertEqual(legacy.counts()["pending"],0)
        self.manifest=dict(self.manifest,accounts=[])
        self.assertEqual(post(*self.signed(2)),503)
if __name__=="__main__":unittest.main()
