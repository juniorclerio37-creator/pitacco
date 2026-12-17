import hashlib
import json
import tempfile
import unittest
from dataclasses import replace
from pathlib import Path
from event_codec import EventCodec
from inbox import Inbox,InboxUnavailable
from multishop_inbox import MultiShopInboxRouter
from verify_event import InvalidEvent
from test_multishop_admission import scope,event

def fixture(i):
    # Three separate shops, one Pitacco establishment.
    s=replace(scope(i),store_id=scope(1).store_id)
    row=dict(environment="production",authorized=True,store_id=s.store_id,
        connection_id=s.connection_id,app_id=s.app_id,app_shop_id=s.app_shop_id,
        shop_id=s.shop_id,slot=i)
    return s,row

class MultiShopInboxTest(unittest.TestCase):
    def test_three_accounts_one_store_no_cross_queue_or_duplicate(self):
        with tempfile.TemporaryDirectory() as folder:
            records=[];inboxes={};secrets={};scopes=[]
            for i in (1,2,3):
                s,r=fixture(i);records.append(r);scopes.append(s)
                inboxes[s.connection_id]=Inbox(Path(folder),scope=s,codec=EventCodec(bytes([i])*32))
                secrets[s.connection_id]=("synthetic-shop-secret-"+str(i)).encode()
            router=MultiShopInboxRouter(records,inboxes,secrets.__getitem__)
            for s in scopes:
                raw=event(s)["payload"]
                sig=hashlib.md5(raw+secrets[s.connection_id]).hexdigest()
                result=router.record(raw,sig)
                self.assertEqual(result["connection_id"],s.connection_id)
                self.assertFalse(result["duplicate"])
                self.assertTrue(router.record(raw,sig)["duplicate"])
                with self.assertRaises(InvalidEvent):
                    inboxes[scopes[0 if s!=scopes[0] else 1].connection_id].record(raw,sig,secrets[s.connection_id])
            for s in scopes:
                q=inboxes[s.connection_id]
                self.assertEqual(q.counts()["pending"],1)
                self.assertEqual(q.pending_order()["app_shop_id"],s.app_shop_id)
                self.assertNotIn(event(s)["payload"],q.path.read_bytes())

    def test_binding_and_encryption_required(self):
        with tempfile.TemporaryDirectory() as folder:
            s,r=fixture(1)
            with self.assertRaises(InboxUnavailable):
                Inbox(folder,scope=s)
            codec=EventCodec(b"x"*32)
            Inbox(folder,scope=s,codec=codec)
            with self.assertRaises(InboxUnavailable):
                Inbox(folder,scope=replace(s,shop_id="9000000000000000099"),codec=codec)
