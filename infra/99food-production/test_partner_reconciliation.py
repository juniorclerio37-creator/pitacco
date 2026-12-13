import hashlib
import unittest
from partner_reconciliation import reconcile_partner
from project_order import request_id
from test_project_order import fixture as detail_fixture, ORDER
from test_verify_event import fixture, encoded
from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID


def row():
    e = fixture(type="deliveryStatus", data={"order_id": ORDER, "delivery_status": 140})
    raw = encoded(e)
    return {"app_id": APP_ID, "app_shop_id": APP_SHOP_ID, "shop_id": SHOP_ID,
            "event_type": "deliveryStatus", "order_id": str(ORDER),
            "provider_timestamp": e["timestamp"], "payload": raw,
            "body_sha256": hashlib.sha256(raw).hexdigest()}


class Reader:
    def __init__(self, mode="platform"):
        self.calls = []
        self.mode = mode
    def detail(self, oid):
        self.calls.append(oid)
        return detail_fixture(self.mode)


class DB:
    def __init__(self, enabled=True, admitted=True, outcome="advance"):
        self.enabled, self.present, self.outcome = enabled, admitted, outcome
        self.calls = []
    def partner_enabled(self):
        return self.enabled
    def admitted(self, oid, rid):
        return self.present
    def record_partner(self, *args):
        self.calls.append(args)
        return self.outcome


class PartnerReconciliationTests(unittest.TestCase):
    def test_disabled(self):
        db, reader = DB(False), Reader()
        self.assertEqual(reconcile_partner(row(), db, reader, enabled=True), {"status":"disabled"})
        self.assertEqual(reader.calls, [])
        self.assertEqual(db.calls, [])

    def test_bound_persistence_and_replay(self):
        for outcome in ("advance", "duplicate", "stale", "review"):
            db, reader, r = DB(outcome=outcome), Reader(), row()
            self.assertEqual(reconcile_partner(r, db, reader, enabled=True,
                             clock=lambda: 1797160000), {"status": outcome})
            self.assertEqual(reader.calls, [str(ORDER)])
            self.assertEqual(db.calls[0][:4], (str(ORDER), request_id(ORDER),
                             r["provider_timestamp"], 140))
            self.assertEqual(db.calls[0][-1], 1797160000)

    def test_no_write_without_admission_or_for_own_delivery(self):
        db = DB(admitted=False)
        self.assertEqual(reconcile_partner(row(), db, Reader(), enabled=True), {"status":"not_admitted"})
        self.assertEqual(db.calls, [])
        db = DB()
        self.assertEqual(reconcile_partner(row(), db, Reader("own"), enabled=True), {"status":"not_partner"})
        self.assertEqual(db.calls, [])

    def test_integrity_and_freshness(self):
        db, reader, r = DB(), Reader(), row()
        r["payload"] += b" "
        with self.assertRaises(ValueError):
            reconcile_partner(r, db, reader, enabled=True)
        self.assertEqual(reader.calls, [])
        times = iter((100, 126))
        self.assertEqual(reconcile_partner(row(), db, reader, enabled=True,
                         clock=lambda: next(times)), {"status":"deferred"})
        self.assertEqual(db.calls, [])


if __name__ == "__main__":
    unittest.main()
