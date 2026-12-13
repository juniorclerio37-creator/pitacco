import hashlib
import json
import unittest

from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID, InvalidEvent, verify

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


if __name__ == "__main__":
    unittest.main()
