import unittest
from multishop_manifest_sync import synchronize
from test_multishop_runtime import row

def manifest(rows=(),enabled=True):
    return {"version":1,"enabled":enabled,"accounts":list(rows)}

class ManifestSyncTests(unittest.TestCase):
    def test_automatically_adds_three_verified_accounts(self):
        rows=[row(i) for i in (1,2,3)]
        new,result=synchronize(manifest(),lambda _:rows,lambda scope:True)
        self.assertEqual(new["accounts"],sorted(rows,key=lambda r:r["connection_id"]))
        self.assertEqual(result["eligible"],3)
    def test_disabled_does_not_access_database_or_vault(self):
        old=manifest(enabled=False)
        def fail(*_):self.fail("unexpected access")
        self.assertEqual(synchronize(old,fail,fail),(old,{"status":"disabled"}))
    def test_revocation_and_failed_account_do_not_block_other(self):
        rows=[row(i) for i in (1,2,3)]
        new,result=synchronize(manifest(rows),lambda _:rows[1:],
            lambda scope:scope.connection_id==rows[2]["connection_id"])
        self.assertEqual(new["accounts"],[rows[2]])
        self.assertEqual(result["vault_unavailable"],1)
    def test_binding_or_flags_changed_during_inspection(self):
        rows=[row(i) for i in (1,2,3)]
        snapshots=iter([rows,[rows[0],dict(rows[1],actions=False)]])
        new,result=synchronize(manifest(),lambda _:next(snapshots),lambda _:True)
        self.assertEqual(new["accounts"],[rows[0]])
        self.assertEqual(result["changed_during_check"],2)
    def test_duplicate_or_untrusted_fields_rejected(self):
        for rows in ([row(1),row(1)],[dict(row(1),credential="no")]):
            with self.assertRaises(ValueError):
                synchronize(manifest(),lambda _:rows,lambda _:True)
    def test_db_failure_not_treated_as_empty_registry(self):
        def fail(_):raise RuntimeError("unavailable")
        with self.assertRaises(RuntimeError):
            synchronize(manifest([row(1)]),fail,lambda _:True)
if __name__=="__main__":unittest.main()
