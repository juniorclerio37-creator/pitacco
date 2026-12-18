import hashlib
import tempfile
import time
import unittest
from pathlib import Path
from inbox import Inbox
from review_recovery_worker import cycle
from test_intake_worker import DB,Reader
from test_verify_event import fixture,encoded,sign,SECRET
from unittest.mock import patch

class ReviewRecoveryTests(unittest.TestCase):
    def setUp(self):
        t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup)
        self.inbox=Inbox(Path(t.name))
        self.now=int(time.time())
        raw=encoded(fixture(timestamp=self.now))
        self.inbox.record(raw,sign(raw),SECRET)
        self.digest=hashlib.sha256(raw).hexdigest()
        self.inbox.finish_order(self.digest,"review")
        self.db=DB()
        self.db.admission_privacy_ready=lambda:True
    def test_review_recovered_and_no_second_admission(self):
        self.assertEqual(cycle(self.inbox,self.db,Reader(),clock=lambda:self.now),"admitted")
        self.assertEqual(self.inbox.counts()["done"],1)
        self.assertEqual(cycle(self.inbox,self.db,Reader(),clock=lambda:self.now),"idle")
        self.assertEqual(self.db.calls,1)
    def test_failed_validation_has_durable_cooldown(self):
        with patch("review_recovery_worker.process_new_order",return_value={"status":"review"}) as work:
            self.assertEqual(cycle(self.inbox,self.db,Reader(),clock=lambda:self.now),"review")
            self.assertEqual(cycle(self.inbox,self.db,Reader(),clock=lambda:self.now+1),"idle")
            self.assertEqual(cycle(self.inbox,self.db,Reader(),clock=lambda:self.now+61),"review")
            self.assertEqual(work.call_count,2)
        self.assertEqual(self.inbox.counts()["review"],1)
    def test_crash_after_commit_does_not_read_provider(self):
        self.db.saved=True
        reader=Reader()
        self.assertEqual(cycle(self.inbox,self.db,reader,clock=lambda:self.now),"duplicate")
        self.assertEqual(reader.calls,0)
    def test_privacy_gate_blocks_recovery(self):
        self.db.admission_privacy_ready=lambda:False
        self.assertEqual(cycle(self.inbox,self.db,Reader(),clock=lambda:self.now),"disabled")
        self.assertEqual(self.inbox.counts()["review"],1)
