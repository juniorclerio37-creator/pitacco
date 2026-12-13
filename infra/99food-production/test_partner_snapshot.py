import unittest
from partner_snapshot import merge_partner_snapshot
from test_verify_event import fixture as event_fixture
from test_project_order import fixture as detail_fixture, ORDER


def event(status, ts=1797160000):
    e = event_fixture(type="deliveryStatus", data={"order_id": ORDER, "delivery_status": status})
    e["timestamp"] = ts
    return e


def detail(status=200, mode="platform"):
    d = detail_fixture(mode)
    d["data"]["order_info"]["status"] = status
    return d


class PartnerSnapshotTests(unittest.TestCase):
    def start(self):
        return merge_partner_snapshot(None, event(140), detail())["snapshot"]

    def test_late_and_duplicate_events(self):
        old = self.start()
        for e, expected in [(event(130, 1797159999), "stale"),
                            (event(140), "duplicate"), (event(150), "review")]:
            self.assertEqual(merge_partner_snapshot(old, e, detail()),
                             {"status": expected, "snapshot": old})

    def test_later_reassignment_can_restart_progress(self):
        old = self.start()
        for code, ts in [(180, 1797160001), (120, 1797160002)]:
            r = merge_partner_snapshot(old, event(code, ts), detail())
            self.assertEqual(r["status"], "advance")
            old = r["snapshot"]
        self.assertEqual(old["state"], "courier_on_way")
        self.assertFalse(old["new_dispatch_allowed"])

    def test_terminal_needs_official_detail(self):
        old = self.start()
        r = merge_partner_snapshot(old, event(160, 1797160001), detail())
        self.assertEqual(r["snapshot"]["state"], "checking")
        r = merge_partner_snapshot(old, event(120, 1797159999), detail(600))
        self.assertEqual(r["snapshot"]["state"], "delivered")
        self.assertEqual(r["snapshot"]["provider_timestamp"], old["provider_timestamp"])
        final = r["snapshot"]
        self.assertEqual(merge_partner_snapshot(final, event(140, 1797160002), detail()),
                         {"status": "review", "snapshot": final})
        self.assertEqual(merge_partner_snapshot(final, event(160, 1797160002), detail(921))["status"], "review")

    def test_scope_and_test_marker(self):
        old = self.start()
        with self.assertRaises(ValueError):
            merge_partner_snapshot({**old, "order_id": "123"}, event(150), detail())
        e = event(140)
        e["data"]["is_test"] = True
        with self.assertRaises(ValueError):
            merge_partner_snapshot(None, e, detail())
        self.assertEqual(merge_partner_snapshot(None, event(140), detail(mode="own"))["status"], "not_partner")


if __name__ == "__main__":
    unittest.main()
