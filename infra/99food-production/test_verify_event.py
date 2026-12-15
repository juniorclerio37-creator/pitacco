import hashlib
import json
import unittest

from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID, InvalidEvent, verify, verify_for_shop

SECRET = b"fixture-production-secret-not-real"
ORDER = 5764709462220803681


def fixture(**overrides):
    event = {"app_id": int(APP_ID), "app_shop_id": APP_SHOP_ID,
             "type": "orderNew", "timestamp": 1797157691,
             "data": {"order_id": ORDER, "is_test": 0,
                      "order_info": {"order_id": ORDER,
                                     "shop": {"shop_id": int(SHOP_ID),
                                              "app_shop_id": APP_SHOP_ID}}}}
    event.update(overrides)
    return event


def sign(raw):
    return hashlib.md5(raw + SECRET).hexdigest()


def encoded(event):
    return json.dumps(event, ensure_ascii=False).encode()


class VerificationTest(unittest.TestCase):
    def checked(self, event):
        raw = encoded(event)
        return verify(raw, sign(raw), SECRET)

    def test_exact_64_bit_ids(self):
        result = self.checked(fixture())
        self.assertEqual(result["order_id"], str(ORDER))
        self.assertEqual(result["app_id"], APP_ID)
        self.assertEqual(result["shop_id"], SHOP_ID)
        self.assertEqual(result["environment"], "production")

    def test_signature_is_over_exact_bytes(self):
        raw = encoded(fixture())
        with self.assertRaises(InvalidEvent):
            verify(raw + b"\n", sign(raw), SECRET)
        with self.assertRaises(InvalidEvent):
            verify(raw, sign(raw), b"wrong-production-secret")

    def test_sandbox_and_other_stores_rejected(self):
        for event in (fixture(app_id=5764607563784521776),
                      fixture(app_shop_id="10001"),
                      fixture(data={"order_id": ORDER, "is_test": 1}),
                      fixture(data={"order_id": ORDER, "is_test": True}),
                      fixture(data={"order_id": ORDER, "is_test": "0"}),
                      fixture(data={"order_id": ORDER, "shop": {
                          "shop_id": 5764620088700830453,
                          "app_shop_id": APP_SHOP_ID}})):
            with self.subTest(event=event):
                with self.assertRaises(InvalidEvent):
                    self.checked(event)

    def test_duplicate_keys_rejected_even_with_valid_signature(self):
        raw = encoded(fixture()).replace(b'"order_id":', b'"order_id": 1, "order_id":', 1)
        with self.assertRaises(InvalidEvent):
            verify(raw, sign(raw), SECRET)

    def test_invalid_order_id_and_conflicting_nested_id(self):
        for data in ({"order_id": float(ORDER)}, {"order_id": True},
                     {"order_id": "9223372036854775808"},
                     {"order_id": ORDER, "order_info": {"order_id": 123}}):
            with self.subTest(data=data):
                with self.assertRaises(InvalidEvent):
                    self.checked(fixture(data=data))

    def test_order_events(self):
        for kind in ("orderConfirm", "orderReady", "orderCancel",
                     "orderPartialCancel", "orderFinish", "orderCancelApply",
                     "orderRefundApply"):
            self.assertEqual(self.checked(fixture(type=kind, data={"order_id": ORDER}))["event_type"], kind)

    def test_delivery_and_shop_event(self):
        self.assertEqual(self.checked(fixture(type="deliveryStatus", data={"order_id": ORDER, "delivery_status": 150}))["event_type"], "deliveryStatus")
        self.assertIsNone(self.checked(fixture(type="shopStatus", data={"biz_status": 2}))["order_id"])
        with self.assertRaises(InvalidEvent):
            self.checked(fixture(type="deliveryStatus", data={"order_id": ORDER, "delivery_status": 999}))

    def test_unsupported_event_fails_closed(self):
        with self.assertRaises(InvalidEvent):
            self.checked(fixture(type="unknown"))

    def test_hash_stable_for_identical_retry(self):
        self.assertEqual(self.checked(fixture())["body_sha256"], self.checked(fixture())["body_sha256"])


class MultiShopVerificationTest(unittest.TestCase):
    def setUp(self):
        self.secondary_app_shop = "fixture-secondary"
        self.secondary_shop = "9000000000000000001"
        self.secondary_secret = b"secondary-fixture-secret-not-real"
        self.event = fixture(app_shop_id=self.secondary_app_shop,
                             data={"order_id": ORDER, "shop": {
                                 "shop_id": self.secondary_shop,
                                 "app_shop_id": self.secondary_app_shop}})

    def check(self, event, secret=None, **scope):
        raw = encoded(event)
        expected = dict(app_id=APP_ID, app_shop_id=self.secondary_app_shop,
                        shop_id=self.secondary_shop)
        expected.update(scope)
        signature = hashlib.md5(raw + (secret or self.secondary_secret)).hexdigest()
        return verify_for_shop(raw, signature, self.secondary_secret, **expected)

    def test_secondary_scope_is_explicit_and_exact(self):
        result = self.check(self.event)
        self.assertEqual(result["shop_id"], self.secondary_shop)
        self.assertEqual(result["app_shop_id"], self.secondary_app_shop)
        self.assertEqual(result["order_id"], str(ORDER))

    def test_legacy_entrypoint_still_rejects_secondary_shop(self):
        raw = encoded(self.event)
        signature = hashlib.md5(raw + self.secondary_secret).hexdigest()
        with self.assertRaises(InvalidEvent):
            verify(raw, signature, self.secondary_secret)

    def test_wrong_scope_or_secret_rejected(self):
        for scope in (dict(app_id="2"), dict(app_shop_id=APP_SHOP_ID),
                      dict(shop_id=SHOP_ID), dict(app_shop_id="")):
            with self.subTest(scope=scope), self.assertRaises(InvalidEvent):
                self.check(self.event, **scope)
        with self.assertRaises(InvalidEvent):
            self.check(self.event, secret=SECRET)

    def test_nested_shop_conflict_and_test_marker_rejected(self):
        for data in ({"order_id": ORDER, "shop": {"shop_id": SHOP_ID,
                                                 "app_shop_id": self.secondary_app_shop}},
                     {"order_id": ORDER, "is_test": 1}):
            with self.subTest(data=data), self.assertRaises(InvalidEvent):
                self.check(dict(self.event, data=data))


class ProductionShopRegistryTest(unittest.TestCase):
    def row(self, slot=1, store="tenant-a", **overrides):
        row = dict(environment="production", authorized=True, app_id=APP_ID,
                   app_shop_id=f"fixture-{store}-{slot}", shop_id=str(9000000000000000000+slot+(0 if store=="tenant-a" else 10)),
                   store_id=store, connection_id=f"{store}-{slot}", slot=slot)
        row.update(overrides)
        return row

    def event(self, row):
        return encoded(fixture(app_id=row["app_id"], app_shop_id=row["app_shop_id"],
                               data={"order_id": ORDER, "shop": {"shop_id": row["shop_id"], "app_shop_id": row["app_shop_id"]}}))

    def test_three_per_store_and_correct_routing(self):
        from verify_event import ProductionShopRegistry
        rows = [self.row(slot, store) for store in ("tenant-a", "tenant-b") for slot in (1,2,3)]
        registry = ProductionShopRegistry(rows)
        secrets = {row["connection_id"]: ("fixture-secret-"+row["connection_id"]).encode() for row in rows}
        for row in rows:
            raw = self.event(row)
            result = registry.verify(raw, hashlib.md5(raw+secrets[row["connection_id"]]).hexdigest(), secrets.__getitem__)
            self.assertEqual(result["connection_id"], row["connection_id"])
            self.assertEqual(result["store_id"], row["store_id"])
            self.assertEqual(result["slot"], row["slot"])

    def test_invalid_or_duplicate_configuration(self):
        from verify_event import ProductionShopRegistry
        a = self.row()
        for b in (self.row(4), self.row(2, authorized=False), self.row(2, environment="sandbox"),
                  self.row(2, app_shop_id=a["app_shop_id"]), self.row(2, shop_id=a["shop_id"]),
                  self.row(2, connection_id=a["connection_id"]), self.row(1, app_shop_id="other", shop_id="9000000000000000099", connection_id="other")):
            with self.subTest(binding=b), self.assertRaises(InvalidEvent):
                ProductionShopRegistry([a,b])

    def test_unknown_scope_never_resolves_credentials(self):
        from verify_event import ProductionShopRegistry
        registry = ProductionShopRegistry([self.row()])
        raw = self.event(self.row(2))
        with self.assertRaises(InvalidEvent):
            registry.verify(raw, sign(raw), lambda _: self.fail("unexpected credential lookup"))

    def test_wrong_signature_and_cross_shop_rejected(self):
        from verify_event import ProductionShopRegistry
        a,b = self.row(),self.row(2)
        registry = ProductionShopRegistry([a,b])
        raw = self.event(b)
        with self.assertRaises(InvalidEvent):
            registry.verify(raw, sign(raw), lambda _: b"wrong-fixture-secret")
        raw = self.event(dict(b,shop_id=a["shop_id"]))
        with self.assertRaises(InvalidEvent):
            registry.verify(raw, sign(raw), lambda _: SECRET)


if __name__ == "__main__":
    unittest.main()
