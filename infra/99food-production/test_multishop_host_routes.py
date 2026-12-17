import unittest
import hashlib
import tempfile
from pathlib import Path
from unittest.mock import patch
from inbox import Inbox
from event_codec import EventCodec
from multishop_receiver_host import build_inbox
from multishop_courier_host import route_courier
from test_multishop_runtime import row
from test_multishop_admission import scope,event
from verify_event import InvalidEvent
import json

class HostRoutesTest(unittest.TestCase):
    def test_legacy_and_scoped_queues_are_separate(self):
        s=scope(1);record=row(1)
        with tempfile.TemporaryDirectory() as folder:
            p=Path(folder);legacy=Inbox(p,codec=EventCodec(b'l'*32))
            with patch.dict("os.environ",{"PITACCO_99FOOD_MULTISHOP_RECEIVER_ENABLED":"false"}):
                self.assertIs(build_inbox(legacy,p,p),legacy)
            (p/"pitacco-99food-multishop-registry").write_text(json.dumps([record]))
            secret=b'synthetic-scoped-secret'
            (p/("pitacco-99food-production-inbox-key-"+s.connection_id)).write_bytes(b's'*32)
            (p/("pitacco-99food-production-app-secret-"+s.connection_id)).write_bytes(secret)
            with patch.dict("os.environ",{"PITACCO_99FOOD_MULTISHOP_RECEIVER_ENABLED":"true"}):
                inbox=build_inbox(legacy,p,p,lookup=lambda:[record])
            raw=event(s)["payload"];sig=hashlib.md5(raw+secret).hexdigest()
            self.assertTrue(inbox.record(raw,sig,b'legacy-secret')['recorded'])
            self.assertEqual(legacy.counts()["pending"],0)
            self.assertEqual(inbox.scoped.inboxes[s.connection_id].counts()["pending"],1)
            with self.assertRaises(InvalidEvent):inbox.record(raw,"0"*32,secret)
    def test_disabled_scoped_delivery_never_falls_back(self):
        s=scope(1)
        class DB:
            def query(self,q):return True
            def resolve_delivery_scope(self,*args):return None
        def fail(*args,**kwargs):self.fail("unexpected token or registry")
        self.assertEqual(route_courier(s.connection_id,s.store_id,"1234",db=DB(),manifest_loader=fail,token=fail),{"status":"blocked"})
