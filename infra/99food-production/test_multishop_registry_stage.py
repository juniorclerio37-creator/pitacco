import unittest
from multishop_registry_stage import snapshot
from test_multishop_runtime import row,DB

class RegistryStageTests(unittest.TestCase):
    def test_excludes_revoked_or_changed_accounts(self):
        rows=[row(i) for i in (1,2,3)]
        manifest=dict(enabled=True,accounts=rows)
        live=[rows[0],dict(rows[1],actions=False)]
        self.assertEqual(snapshot(manifest,DB(live)),[rows[0]])
    def test_disabled_manifest_has_empty_registry(self):
        self.assertEqual(snapshot(dict(enabled=False,accounts=[row(1)]),DB([row(1)])),[])
    def test_registry_matches_all_three_exact_bindings(self):
        rows=[row(i) for i in (3,1,2)]
        self.assertEqual(snapshot(dict(enabled=True,accounts=rows),DB(rows)),
                         sorted(rows,key=lambda r:r["connection_id"]))
