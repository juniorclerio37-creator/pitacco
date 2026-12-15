"""Production-only 99Food signature and envelope verification.

No HTTP listener, credentials, order mutation, or provider ACK in this module.
Preserve exact signed bytes and Python's arbitrary-precision integer parsing.
"""
import hashlib
import hmac
import json
import re

APP_ID = "5764607618813790295"
SHOP_ID = "5764608224175853542"
APP_SHOP_ID = "8732707e-e0e4-47af-b930-3e7d2d9042b9"
MAX_BODY = 1_048_576
ORDER_EVENTS = frozenset((
    "orderNew", "orderConfirm", "orderReady", "orderCancel",
    "orderPartialCancel", "orderFinish", "orderCancelApply",
    "orderRefundApply", "deliveryStatus",
))


class InvalidEvent(ValueError):
    pass


def unique_object(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise InvalidEvent("duplicate_json_key")
        obj[key] = value
    return obj


def invalid_constant(_):
    raise InvalidEvent("invalid_json_constant")


def exact_id(value):
    if type(value) not in (str, int):
        raise InvalidEvent("invalid_id")
    value = str(value)
    if not re.fullmatch(r"[1-9][0-9]{0,18}", value) or int(value) > 9223372036854775807:
        raise InvalidEvent("invalid_id")
    return value


def reject_test_marker(obj):
    if isinstance(obj, dict) and "is_test" in obj:
        v = obj["is_test"]
        if not (v is False or type(v) is int and v == 0):
            raise InvalidEvent("test_or_unknown_environment")


def decode_event(raw):
    """Decode a verified raw envelope; official data may be an object or JSON string."""
    try:
        event=json.loads(raw.decode("utf-8"),object_pairs_hook=unique_object,parse_constant=invalid_constant)
        if not isinstance(event,dict):
            raise InvalidEvent("invalid_envelope")
        if isinstance(event.get("data"),str):
            event["data"]=json.loads(event["data"],object_pairs_hook=unique_object,parse_constant=invalid_constant)
        if not isinstance(event.get("data"),dict):
            raise InvalidEvent("invalid_data")
        return event
    except (ValueError,RecursionError,UnicodeError) as exc:
        raise InvalidEvent("invalid_json") from exc


def verify_for_shop(raw, signature, secret, *, app_id, app_shop_id, shop_id):
    """Verify one independently authorized production shop.

    The caller must load the expected scope and secret from trusted configuration,
    not from the webhook payload. This function does not authorize a shop or
    resolve the receiving Pitacco store. Existing callers remain on verify().
    """
    app_id = exact_id(app_id)
    shop_id = exact_id(shop_id)
    if not isinstance(app_shop_id, str) or not 0 < len(app_shop_id) <= 200 or app_shop_id.strip() != app_shop_id:
        raise InvalidEvent("credential_scope_unavailable")
    if not isinstance(raw, bytes) or not 0 < len(raw) <= MAX_BODY:
        raise InvalidEvent("invalid_body")
    if not isinstance(secret, bytes) or not 16 <= len(secret) <= 512:
        raise InvalidEvent("credential_unavailable")
    if not isinstance(signature, str) or not re.fullmatch(r"[a-fA-F0-9]{32}", signature):
        raise InvalidEvent("invalid_signature")
    # MD5(raw body + app secret) is the exact provider-defined protocol,
    # not a password hashing or general-purpose signing construction.
    expected = hashlib.md5(raw + secret).hexdigest()
    if not hmac.compare_digest(expected, signature.lower()):
        raise InvalidEvent("invalid_signature")
    event = decode_event(raw)
    if not isinstance(event, dict) or exact_id(event.get("app_id")) != app_id:
        raise InvalidEvent("app_scope")
    if event.get("app_shop_id") != app_shop_id:
        raise InvalidEvent("store_scope")
    reject_test_marker(event)
    kind = event.get("type")
    if not isinstance(kind, str) or kind not in ORDER_EVENTS | {"shopStatus", "autoOnlineResult"}:
        # Unknown events require explicit review before production activation.
        raise InvalidEvent("unsupported_event")
    timestamp = event.get("timestamp")
    if type(timestamp) is not int or not 0 < timestamp <= 253402300799:
        raise InvalidEvent("invalid_timestamp")
    data = event.get("data")
    if not isinstance(data, dict):
        raise InvalidEvent("invalid_data")
    reject_test_marker(data)
    order_id = None
    if kind in ORDER_EVENTS:
        order_id = exact_id(data.get("order_id"))
        info = data.get("order_info")
        if info is not None:
            if not isinstance(info, dict):
                raise InvalidEvent("invalid_order_info")
            reject_test_marker(info)
            if "order_id" in info and exact_id(info["order_id"]) != order_id:
                raise InvalidEvent("order_scope")
        for obj in (data, info):
            if isinstance(obj, dict) and "shop" in obj:
                shop = obj["shop"]
                if not isinstance(shop, dict) or exact_id(shop.get("shop_id")) != shop_id or shop.get("app_shop_id") != app_shop_id:
                    raise InvalidEvent("shop_scope")
    if kind == "deliveryStatus" and (type(data.get("delivery_status")) is not int or data["delivery_status"] not in (120,130,140,150,160,170,180,190)):
        raise InvalidEvent("unknown_delivery_status")
    if kind == "shopStatus" and (type(data.get("biz_status")) is not int or data["biz_status"] not in (1,2)):
        raise InvalidEvent("unknown_shop_status")
    return {"environment": "production", "app_id": app_id,
            "app_shop_id": app_shop_id, "shop_id": shop_id,
            "event_type": kind, "order_id": order_id,
            "timestamp": timestamp, "body_sha256": hashlib.sha256(raw).hexdigest()}


def verify(raw, signature, secret):
    """Legacy production scope: unchanged until explicit multi-shop activation."""
    return verify_for_shop(raw, signature, secret, app_id=APP_ID,
                           app_shop_id=APP_SHOP_ID, shop_id=SHOP_ID)
