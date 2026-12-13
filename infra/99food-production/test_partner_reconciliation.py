import hashlib
import unittest
from partner_reconciliation import reconcile_partner, rider_fields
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
    def __init__(self, mode="platform", status=200):
        self.calls = []
        self.mode = mode
        self.status=status
    def detail(self, oid):
        self.calls.append(oid)
        f=detail_fixture(self.mode)
        f["data"]["order_info"]["status"]=self.status
        return f


class DB:
    def __init__(self, enabled=True, admitted=True, outcome="advance"):
        self.enabled, self.present, self.outcome = enabled, admitted, outcome
        self.calls = []
    def partner_enabled(self):
        return self.enabled
    def admitted(self, oid, rid):
        return self.present
    def complete_native(self,*args):
        self.calls.append(args)
        return self.outcome
    def record_partner(self, *args):
        self.calls.append(args)
        return self.outcome


class PartnerReconciliationTests(unittest.TestCase):
    def test_rider_fields_and_reassignment(self):
        data={"rider_name":" Test Rider ","rider_phone":"+55 (11) 99999-9999","delivery_status":140}
        self.assertEqual(rider_fields({"data":data}),("Test Rider","+5511999999999"))
        self.assertEqual(rider_fields({"data":dict(data,delivery_status=180)}),(None,None))
        self.assertEqual(rider_fields({"data":{"customer_name":"Customer","customer_phone":"11999999999"}}),(None,None))
        self.assertEqual(rider_fields({"data":dict(data,rider_phone="invalid")} ),("Test Rider",None))

    def test_verified_identity_persisted(self):
        class RiderDB(DB):
            def record_rider(self,*args):
                self.rider=args
                return "advance"
        db=RiderDB()
        r=row()
        e=fixture(type="deliveryStatus",data={"order_id":ORDER,"delivery_status":140,"rider_name":"Test Rider","rider_phone":"11999999999"})
        raw=encoded(e)
        r.update(payload=raw,body_sha256=hashlib.sha256(raw).hexdigest(),provider_timestamp=e["timestamp"])
        self.assertEqual(reconcile_partner(r,db,Reader(),enabled=True,clock=lambda:1797160000),{"status":"advance"})
        self.assertEqual(db.rider[-2:],("Test Rider","11999999999"))
        denied=RiderDB(admitted=False)
        self.assertEqual(reconcile_partner(r,denied,Reader(),enabled=True),{"status":"not_admitted"})
        self.assertFalse(hasattr(denied,"rider"))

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

    def test_finish_requires_fresh_terminal_and_admission(self):
        e=fixture(type="orderFinish",data={"order_id":ORDER})
        raw=encoded(e)
        r=row()
        r.update(event_type="orderFinish",payload=raw,body_sha256=hashlib.sha256(raw).hexdigest())
        db=DB()
        self.assertEqual(reconcile_partner(r,db,Reader(status=400),enabled=True),{"status":"deferred"})
        self.assertEqual(db.calls,[])
        self.assertEqual(reconcile_partner(r,db,Reader(status=600),enabled=True,clock=lambda:1797160000),{"status":"advance"})
        self.assertEqual(db.calls,[(str(ORDER),request_id(ORDER),e["timestamp"],1797160000)])
        self.assertEqual(reconcile_partner(r,DB(admitted=False),Reader(status=600),enabled=True),{"status":"not_admitted"})
        self.assertEqual(reconcile_partner(r,DB(),Reader("own",600),enabled=True),{"status":"not_partner"})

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
