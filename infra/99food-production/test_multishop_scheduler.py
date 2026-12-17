import unittest
from multishop_scheduler import plan,timer_name,managed
from multishop_runtime import validate_records
from test_multishop_runtime import row

class SchedulerTest(unittest.TestCase):
    def test_three_accounts_independent(self):
        records=[row(i) for i in (1,2,3)]
        stop,start=plan(validate_records(records),[])
        self.assertEqual(stop,[])
        self.assertEqual(len(start),21)
        self.assertEqual(len(set(start)),21)
        self.assertTrue(all(managed(s) for s in start))
    def test_revoke_and_disable_lanes(self):
        rows=[row(i) for i in (1,2)]
        _,active=plan(validate_records(rows),[])
        legacy="pitacco-99food-production-intake.timer"
        stop,start=plan(validate_records([dict(rows[0],actions=False,logistics=False)]),active+[legacy])
        self.assertEqual(len(stop),9)
        self.assertEqual(start,[])
        self.assertNotIn(legacy,stop)
    def test_no_global_or_malformed_units(self):
        self.assertFalse(managed("pitacco-99food-multishop@intake.timer"))
        self.assertFalse(managed("pitacco-99food-multishop@actions:../../etc.timer"))
        self.assertFalse(managed("pitacco-99food-multishop-renewal@not-a-uuid.timer"))
    def test_empty_registry_no_starts(self):
        self.assertEqual(plan({},[]),([],[]))
if __name__=="__main__":unittest.main()
