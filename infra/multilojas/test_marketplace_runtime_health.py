import subprocess
import unittest
from unittest.mock import Mock
from marketplace_runtime_health import COMPONENTS,classify,collect,publish,show

TIMER={"LoadState":"loaded","ActiveState":"active","SubState":"waiting"}
SERVICE={"LoadState":"loaded","ActiveState":"inactive","Result":"success","ExecMainExitTimestamp":"Fri 2026-12-18 05:00:00 -03"}
class TestHealth(unittest.TestCase):
    def test_oneshot_inactive_after_success_is_scheduled(self):
        self.assertEqual(classify(TIMER,SERVICE),"scheduled")
        self.assertEqual(classify(TIMER,dict(SERVICE,ExecMainExitTimestamp="")),"not_confirmed")
        self.assertEqual(classify(TIMER,dict(SERVICE,Result="exit-code")),"failed")
        self.assertEqual(classify(TIMER,dict(SERVICE,ActiveState="activating")),"running")
        self.assertEqual(classify(dict(TIMER,ActiveState="inactive"),SERVICE),"inactive")
        self.assertEqual(classify(dict(TIMER,LoadState="not-found"),SERVICE),"missing")
        self.assertEqual(classify({},SERVICE),"unknown")
    def test_collect_only_calls_fixed_units_and_no_journal_or_credentials(self):
        def fake(args,**kwargs):
            self.assertEqual(args[:3],["systemctl","show","--no-pager"])
            self.assertEqual(kwargs["timeout"],2)
            data=TIMER if args[-1].endswith(".timer") else SERVICE
            return subprocess.CompletedProcess(args,0,"\n".join(f"{k}={v}" for k,v in data.items())+"\nToken=not-exported","")
        snapshot=collect(fake)
        self.assertEqual(snapshot,{k:"scheduled" for k in COMPONENTS})
        runner=Mock(return_value=subprocess.CompletedProcess([],0,"t\n",""))
        publish(snapshot,runner)
        self.assertEqual(runner.call_count,1)
        args,kw=runner.call_args
        self.assertNotIn("not-exported",str(args))
        self.assertIn("record_marketplace_runtime_health_v2",kw["input"])
    def test_failure_is_unknown_not_ok_and_invalid_snapshot_never_written(self):
        runner=Mock(side_effect=subprocess.TimeoutExpired("systemctl",2))
        self.assertEqual(show("unit.timer",runner),{})
        self.assertEqual(set(collect(runner).values()),{"unknown"})
        runner.reset_mock()
        with self.assertRaises(ValueError):publish({"untrusted":"secret"},runner)
        runner.assert_not_called()
