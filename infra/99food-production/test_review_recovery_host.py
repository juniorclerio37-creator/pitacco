import hashlib
import sqlite3
import unittest
from review_recovery_host import eligible_ids,defer,recover_one
from unittest.mock import Mock
class RecoveryTests(unittest.TestCase):
    def setUp(self):
        self.now=1797240000
        self.raw=b'event'
        self.row=dict(order_id='123',event_type='orderNew',state='review',provider_timestamp=self.now-300,payload=self.raw,body_sha256=hashlib.sha256(self.raw).hexdigest())
        self.db=Mock()
        self.db.admitted.return_value=False
        self.db.admit.return_value={"status":"admitted"}
        self.reader=Mock()
    def run_case(self,status=200,result='admitted'):
        def prepare(row,reader,admit,*,enabled,recover_accepted):
            self.assertTrue(enabled)
            self.assertEqual(recover_accepted,status==200)
            if result=='admitted':
                return admit('store','req',row['body_sha256'],row['provider_timestamp'],dict(provider_status=status,external_order_number='542039'))
            return {'status':result}
        return recover_one(self.row,self.db,self.reader,prepare,lambda detail,oid:dict(provider_status=status,order_index=542039),lambda oid:'req',str,self.now)
    def test_accepted_recovery(self):
        self.assertEqual(self.run_case(),('admitted',True))
        self.db.admit.assert_called_once()
    def test_review_no_admission(self):
        self.assertEqual(self.run_case(result='review'),('review',False))
        self.db.admit.assert_not_called()
    def test_duplicate_skips_provider(self):
        self.db.admitted.return_value=True
        self.assertEqual(self.run_case(),('already_admitted',True))
        self.reader.detail.assert_not_called()
    def test_old_new_and_terminal(self):
        self.assertEqual(self.run_case(100),('new_event_expired',False))
        self.assertEqual(self.run_case(600),('provider_state_ineligible',False))
        self.db.admit.assert_not_called()
    def test_recent_new(self):
        self.row['provider_timestamp']=self.now-10
        self.assertEqual(self.run_case(100),('admitted',True))
    def test_bad_digest(self):
        self.row['body_sha256']='bad'
        self.assertEqual(self.run_case(),('invalid_event',True))
        self.reader.detail.assert_not_called()
    def test_cooldown(self):
        src=sqlite3.connect(':memory:')
        state=sqlite3.connect(':memory:')
        src.execute('create table production_inbox(order_id,event_type,state,provider_timestamp,received_at)')
        state.execute('create table retry(oid text primary key,retry_at integer)')
        for oid,st,ts in [('1','review',self.now-20),('2','review',self.now-30),('3','done',self.now),('4','review',self.now-90000)]:
            src.execute('insert into production_inbox values(?,?,?,?,?)',(oid,'orderNew',st,ts,ts))
        self.assertEqual(eligible_ids(src,state,self.now),['1','2'])
        defer(state,'1',self.now+120)
        self.assertEqual(eligible_ids(src,state,self.now),['2'])
if __name__=='__main__':unittest.main()
