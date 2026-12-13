import unittest
from reconcile_cancel_event import reconcile
from test_plan_event import Reader, row
from test_project_order import ORDER
from project_order import request_id
from verify_event import decode_event


def event():
    r = row("orderCancel")
    r["provider_timestamp"] = decode_event(r["payload"])["timestamp"]
    return r


class DB:
    def __init__(self, enabled=True, admitted=True, result="cancelled"):
        self.enabled, self.present, self.result = enabled, admitted, result
        self.calls = []
    def admission_enabled(self):
        return self.enabled
    def admitted(self, oid, rid):
        return self.present
    def reconcile_cancel(self, *args):
        self.calls.append(args)
        return {"status": self.result}


class CancellationEventTests(unittest.TestCase):
    def test_disabled_never_reads_or_writes(self):
        for enabled, db in [(False, DB()), (True, DB(enabled=False))]:
            reader = Reader(921)
            self.assertEqual(reconcile(event(), db, reader, enabled=enabled),
                             {"status": "disabled"})
            self.assertEqual(reader.calls, [])
            self.assertEqual(db.calls, [])

    def test_official_status_required(self):
        db, reader = DB(), Reader(400)
        self.assertEqual(reconcile(event(), db, reader, enabled=True),
                         {"status": "deferred"})
        self.assertEqual(db.calls, [])

    def test_fresh_confirmed_and_duplicate(self):
        for status in ("cancelled", "duplicate"):
            db = DB(result=status)
            reader = Reader(921)
            self.assertEqual(reconcile(event(), db, reader, enabled=True,
                                       clock=lambda: 1234567890), {"status": status})
            self.assertEqual(db.calls, [(str(ORDER), request_id(ORDER), 921, 1234567890)])

    def test_unadmitted_and_conflict(self):
        db = DB(admitted=False)
        self.assertEqual(reconcile(event(), db, Reader(921), enabled=True),
                         {"status": "deferred"})
        self.assertEqual(db.calls, [])
        self.assertEqual(reconcile(event(), DB(result="review"), Reader(921),
                                   enabled=True), {"status": "review"})

    def test_stale_read_and_tampered_event(self):
        db, reader = DB(), Reader(921)
        ticks = iter((100, 126))
        self.assertEqual(reconcile(event(), db, reader, enabled=True,
                                   clock=lambda: next(ticks)), {"status": "deferred"})
        self.assertEqual(db.calls, [])
        r = event()
        r["provider_timestamp"] += 1
        reader = Reader(921)
        with self.assertRaises(ValueError):
            reconcile(r, db, reader, enabled=True)
        self.assertEqual(reader.calls, [])

    def test_corrupt_payload_and_unsupported_event(self):
        db, reader = DB(), Reader(921)
        r = event()
        r["payload"] += b" "
        with self.assertRaises(ValueError):
            reconcile(r, db, reader, enabled=True)
        self.assertEqual(reader.calls, [])
        self.assertEqual(reconcile(row("orderReady"), db, reader, enabled=True),
                         {"status": "unsupported"})
        self.assertEqual(db.calls, [])


if __name__ == "__main__":
    unittest.main()
