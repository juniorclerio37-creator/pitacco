import hashlib,json,os,pathlib,pwd,socket,subprocess,sys,tempfile,threading,unittest
from event_codec import EventCodec
from inbox import Inbox
from multishop_receiver_host import build_inbox
from multishop_registry_gate import GateServer,registry,SQL
from verify_event import InvalidEvent,APP_ID,APP_SHOP_ID
from unittest.mock import patch

def row(i):
    return dict(store_id="00000000-0000-4000-8000-000000000001",
        connection_id="10000000-0000-4000-8000-"+str(i).zfill(12),
        app_id=APP_ID,app_shop_id="fixture-"+str(i),shop_id=str(9000000000000000000+i),
        environment="production",authorized=True,slot=i,cutover=1797157690,actions=True,logistics=True)
def event(r,secret):
    raw=json.dumps(dict(type="orderNew",timestamp=1797157691,app_id=r["app_id"],app_shop_id=r["app_shop_id"],
        data=dict(order_id="9000000000000030001"))).encode()
    return raw,hashlib.md5(raw+secret).hexdigest()

class CurrentRegistryTests(unittest.TestCase):
    def test_three_queues_revocation_unavailable_and_legacy(self):
        records=[row(i) for i in (1,2,3)];live=list(records);calls=[]
        def lookup():
            calls.append(1)
            return list(live)
        with tempfile.TemporaryDirectory() as t:
            p=pathlib.Path(t);legacy=Inbox(p,codec=EventCodec(b"L"*32))
            (p/"pitacco-99food-multishop-registry").write_text(json.dumps(records))
            secrets=[]
            for i,r in enumerate(records,1):
                secret=("synthetic-secret-"+str(i)).encode();secrets.append(secret)
                (p/("pitacco-99food-production-inbox-key-"+r["connection_id"])).write_bytes(bytes([i])*32)
                (p/("pitacco-99food-production-app-secret-"+r["connection_id"])).write_bytes(secret)
            with patch.dict(os.environ,{"PITACCO_99FOOD_MULTISHOP_RECEIVER_ENABLED":"true"}):
                inbox=build_inbox(legacy,p,p,lookup=lookup)
            for r,secret in zip(records,secrets):
                raw,sig=event(r,secret)
                with self.assertRaises(InvalidEvent):inbox.record(raw,"0"*32,b"legacy-secret")
                self.assertTrue(inbox.record(raw,sig,b"legacy-secret")["recorded"])
                self.assertTrue(inbox.record(raw,sig,b"legacy-secret")["duplicate"])
            self.assertEqual(len(calls),6)
            q=inbox.scoped.inboxes[records[1]["connection_id"]];before=q.path.read_bytes()
            live.remove(records[1])
            with self.assertRaises(InvalidEvent):inbox.record(*event(records[1],secrets[1]),b"legacy-secret")
            self.assertEqual(q.path.read_bytes(),before)
            self.assertTrue(inbox.record(*event(records[0],secrets[0]),b"legacy-secret")["recorded"])
            def fail():raise OSError("gate_offline")
            inbox.lookup=fail
            with self.assertRaises(OSError):inbox.record(*event(records[2],secrets[2]),b"legacy-secret")
            raw,sig=event(dict(app_id=APP_ID,app_shop_id=APP_SHOP_ID),b"legacy-secret-1234")
            self.assertTrue(inbox.record(raw,sig,b"legacy-secret-1234")["recorded"])
            self.assertEqual(legacy.counts()["pending"],1)

    @unittest.skipUnless(os.geteuid()==0,"root-only peer UID check on VPS")
    def test_socket_peer_uid_and_fixed_query(self):
        nobody=pwd.getpwnam("nobody");calls=[]
        def query(sql):
            self.assertEqual(sql,SQL);calls.append(sql);return [row(1)]
        with tempfile.TemporaryDirectory(prefix="pitacco-gate-") as t:
            p=pathlib.Path(t);os.chown(p,0,nobody.pw_gid);p.chmod(0o750)
            sock=p/"registry.sock"
            with GateServer(sock,query,nobody.pw_uid) as server:
                th=threading.Thread(target=server.serve_forever,daemon=True);th.start()
                try:
                    with self.assertRaises((OSError,ValueError)):registry(sock)
                    self.assertEqual(calls,[])
                    child="import socket,sys; s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.sendall(sys.argv[2].encode()+b'\\n'); print(s.makefile('rb').readline().decode(),end='')"
                    def run(command):
                        return subprocess.check_output([sys.executable,"-I","-c",child,str(sock),command],user=nobody.pw_uid,group=nobody.pw_gid,extra_groups=[],timeout=5,text=True)
                    self.assertEqual(json.loads(run("registry-v1")),[row(1)])
                    self.assertEqual(run("arbitrary sql"),"")
                    self.assertEqual(calls,[SQL])
                finally:server.shutdown();th.join(timeout=5)
        self.assertFalse(sock.exists())

if __name__=="__main__":
    import sys
    unittest.main()
