import hashlib
import sqlite3
import tempfile
import unittest
from pathlib import Path
from event_codec import EventCodec
from inbox import Inbox
from test_verify_event import fixture,encoded,sign,SECRET

class CodecTests(unittest.TestCase):
    def test_roundtrip_and_random_nonce(self):
        codec=EventCodec(b"k"*32)
        raw=b"synthetic customer address"
        digest=hashlib.sha256(raw).hexdigest()
        a=codec.seal(raw,digest);b=codec.seal(raw,digest)
        self.assertNotEqual(a,b)
        self.assertNotIn(raw,a)
        self.assertEqual(codec.open(a,digest),raw)
        for data,hash_value in ((a[:-1]+bytes([a[-1]^1]),digest),(a,"0"*64)):
            with self.assertRaises(ValueError):codec.open(data,hash_value)
        with self.assertRaises(ValueError):EventCodec(b"x"*32).open(a,digest)

    def test_encrypted_queue_durable_and_exact(self):
        with tempfile.TemporaryDirectory() as tmp:
            codec=EventCodec(b"k"*32)
            raw=encoded(fixture())
            inbox=Inbox(Path(tmp),codec=codec)
            self.assertTrue(inbox.record(raw,sign(raw),SECRET)["recorded"])
            with sqlite3.connect(inbox.path) as db:
                encrypted=db.execute("SELECT payload FROM production_inbox").fetchone()[0]
                self.assertNotEqual(encrypted,raw)
            self.assertNotIn(raw,inbox.path.read_bytes())
            reopened=Inbox(Path(tmp),codec=codec)
            self.assertTrue(reopened.record(raw,sign(raw),SECRET)["duplicate"])
            self.assertEqual(reopened.pending_order()["payload"],raw)
            with self.assertRaises(ValueError):
                Inbox(Path(tmp),codec=EventCodec(b"x"*32)).pending_order()
            self.assertNotEqual(Inbox(Path(tmp)).path,inbox.path)

if __name__=="__main__":
    unittest.main()
