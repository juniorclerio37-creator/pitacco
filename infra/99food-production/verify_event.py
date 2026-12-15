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


class ProductionShopRegistry:
    """Read-only candidate registry built exclusively from trusted backend records.

    Not a persistence layer or authorization grant. The caller is responsible for
    providing only authorized production bindings and resolving secrets in its vault.
    A signed event is returned only after the exact registered identity is verified.
    Legacy receiver continues using verify() until the complete rollout is approved.
    """
    def __init__(self, records):
        self._by_scope = {}
        self._by_shop = set()
        self._by_connection = set()
        slots = set()
        for row in records:
            if row.get("environment") != "production":
                raise InvalidEvent("registry_environment")
            if row.get("authorized") is not True:
                raise InvalidEvent("registry_unauthorized")
            app = exact_id(row.get("app_id"))
            shop = exact_id(row.get("shop_id"))
            app_shop = row.get("app_shop_id")
            store = row.get("store_id")
            connection = row.get("connection_id")
            slot = row.get("slot")
            for value in (app_shop, store, connection):
                if not isinstance(value, str) or not 0 < len(value) <= 200 or value.strip() != value:
                    raise InvalidEvent("registry_identity")
            if type(slot) is not int or not 1 <= slot <= 3:
                raise InvalidEvent("registry_slot")
            key = (app, app_shop)
            # A provider shop and an internal connection must never point to
            # multiple tenants, even under different app identifiers.
            if key in self._by_scope or shop in self._by_shop or connection in self._by_connection or (store, slot) in slots:
                raise InvalidEvent("registry_duplicate")
            self._by_scope[key] = (store, connection, shop, slot)
            self._by_shop.add(shop)
            self._by_connection.add(connection)
            slots.add((store, slot))

    def verify(self, raw, signature, resolve_secret):
        if not isinstance(raw, bytes) or not 0 < len(raw) <= MAX_BODY:
            raise InvalidEvent("invalid_body")
        # Untrusted fields select only a candidate already present in the
        # authorized registry. They cannot introduce or authorize a binding.
        candidate = decode_event(raw)
        app = exact_id(candidate.get("app_id"))
        app_shop = candidate.get("app_shop_id")
        if not isinstance(app_shop, str):
            raise InvalidEvent("store_scope")
        binding = self._by_scope.get((app, app_shop))
        if binding is None:
            raise InvalidEvent("unknown_registry_scope")
        store, connection, shop, slot = binding
        secret = resolve_secret(connection)
        result = verify_for_shop(raw, signature, secret, app_id=app,
                                 app_shop_id=app_shop, shop_id=shop)
        return dict(result, store_id=store, connection_id=connection, slot=slot)
