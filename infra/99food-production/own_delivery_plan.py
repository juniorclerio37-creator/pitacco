"""Staged production own-delivery planning; no network or database writes.

Protocol paths and payload shapes follow the reviewed sandbox implementation
(99food-sandbox-logistics.mjs, 99food-order-core.mjs). A future trusted
adapter must load authenticated local custody, reserve a durable journal and
revalidate immediately before any send. Do not deploy this as an active worker.
"""
import math
import re
import uuid
from project_order import project, request_id
from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID, exact_id
from shop_scope import LEGACY_SCOPE

DISPATCH = "/v1/order/selfdelivery/dispatch"
TRACK = "/v1/order/selfdelivery/updateCourierTrack"
VERIFY = "/v1/order/selfdelivery/verifyDeliveryCode"


def valid_uuid(x):
    try:
        return isinstance(x, str) and str(uuid.UUID(x)) == x
    except (ValueError, TypeError):
        return False


def require(condition, error):
    if not condition:
        raise ValueError(error)


def epoch(x):
    return type(x) is int and 1000000000 <= x <= 9999999999


def limits(value, now):
    require(isinstance(value, dict) and set(value) == {"pickup_time", "delivery_time"}, "limits")
    a, b = value["pickup_time"], value["delivery_time"]
    require(epoch(a) and epoch(b) and a <= b <= now + 86400, "limits")
    return dict(value)


def courier_info(value):
    keys = {"courier_name", "courier_first_name", "courier_last_name",
            "courier_phone_code", "courier_phone"}
    require(isinstance(value, dict) and set(value) == keys, "courier_info")
    for key in ("courier_name", "courier_first_name", "courier_last_name"):
        v = value[key]
        require(isinstance(v, str) and 0 < len(v.strip()) <= 160
                and not any(ord(c) < 32 or ord(c) == 127 for c in v), "courier_info")
    require(isinstance(value["courier_phone_code"], str)
            and re.fullmatch(r"\+[1-9][0-9]{0,2}", value["courier_phone_code"]), "courier_phone")
    require(isinstance(value["courier_phone"], str)
            and re.fullmatch(r"[0-9]{6,15}", value["courier_phone"]), "courier_phone")
    return dict(value)


def coordinate(value, now):
    require(isinstance(value, dict) and set(value) == {"latitude", "longitude", "timestamp"}, "gps")
    lat, lon, ts = value["latitude"], value["longitude"], value["timestamp"]
    require(type(lat) in (int, float) and type(lon) in (int, float)
            and math.isfinite(lat) and math.isfinite(lon)
            and -34 <= lat <= 6 and -74 <= lon <= -28
            and epoch(ts) and now - 60 <= ts <= now + 5, "gps")
    return dict(value)


def plan_own_delivery(state, response, action, *, now, code=None, scope=LEGACY_SCOPE, lifecycle=None):
    require(epoch(now), "clock")
    o, d, c = state["order"], state["delivery"], state["courier"]
    r = o["receipt"]
    oid = exact_id(r["external_order_id"])
    require(all(valid_uuid(x.get("id")) for x in (o, d, c)), "local_id")
    require(state.get("authorized") is True and state.get("admitted") is True
            and all(x.get("store_id") == scope.store_id for x in (o, d, c))
            and d.get("order_id") == o["id"] and d.get("courier_id") == c["id"]
            and c.get("active") is True and c.get("fleet_type") == "propria"
            and o.get("source") == d.get("source") == "99food"
            and d.get("logistics_provider") == r.get("logistics") == "loja"
            and o.get("status") == "accepted" and o.get("preparation_status") == "ready"
            and o.get("request_id") == request_id(oid,scope=scope)
            and r.get("environment") == "production"
            and (r.get("provider_app_id"), r.get("provider_shop_id"),
                 r.get("provider_app_shop_id")) == (scope.app_id, scope.shop_id, scope.app_shop_id)
            and all(r.get(k) is False for k in ("is_test", "test", "provider_sandbox")),
            "local_scope")
    require(scope==LEGACY_SCOPE or r.get("marketplace_connection_id")==scope.connection_id,"connection_scope")
    require(d.get("status") == "retirada" and state.get("custody_confirmed") is True
            and d.get("collected_at") is not None
            and d.get("delivery_code_verified_at") is None
            and state.get("return_active") is False, "custody")
    p = lifecycle(response,oid) if lifecycle is not None and scope!=LEGACY_SCOPE else project(response, oid,scope=scope)
    status = p["provider_status"]
    require(p["mode"] == "own" and not p["terminal"]
            and (status == r.get("provider_status") or (action in ("track","verify_code") and status in (400,500) and r.get("provider_status") in (400,500))), "provider_state")
    params = {"order_id": int(oid)}
    if action == "dispatch":
        # Ready may already report 400; do not guess that dispatch is allowed
        # or that physical departure has occurred. Require verified 200.
        require(status == 200 and state.get("departure_confirmed") is True
                and state.get("dispatch_confirmed") is False, "dispatch_state")
        params.update(courier_info=courier_info(c.get("provider_info")),
                      limit_time=limits(state.get("limit_time"), now))
        path = DISPATCH
    elif action == "track":
        require(status in (400, 500) and (state.get("dispatch_confirmed") is True or state.get("ready_after_departure") is True)
                and state.get("gps_courier_id") == c["id"], "tracking_state")
        params.update(coordinate=coordinate(state.get("coordinate"), now),
                      limit_time=limits(state.get("limit_time"), now))
        path = TRACK
    elif action == "verify_code":
        require(status in (400, 500) and (state.get("dispatch_confirmed") is True or state.get("ready_after_departure") is True)
                and state.get("arrival_confirmed") is True
                and d.get("arrived_at") is not None
                and d.get("requires_delivery_code") is True, "code_state")
        require(isinstance(code, str) and re.fullmatch(r"[0-9]{4}", code), "code_format")
        # Numeric wire value matches the sandbox contract. Never journal code.
        params["delivery_code"] = int(code)
        path = VERIFY
    else:
        raise ValueError("unknown_action")
    return {"path": path, "params": params, "delivery_id": d["id"]}


def confirmation(action, ack, after, oid, *, scope=LEGACY_SCOPE, lifecycle=None):
    """Classify a fresh official read after a single reserved POST.

    Do not interpret a timeout as an invalid PIN or success. GPS confirms
    only provider acknowledgement, never arrival or delivery completion.
    """
    if not isinstance(ack, dict) or type(ack.get("errno")) is not int or ack["errno"] != 0:
        return "review"
    if action == "track":
        return "acknowledged"
    p = lifecycle(after,oid) if lifecycle is not None and scope!=LEGACY_SCOPE else project(after, oid,scope=scope)
    if p["mode"] != "own":
        return "review"
    if action == "dispatch" and p["provider_status"] in (400, 500):
        return "confirmed"
    if action == "verify_code" and p["provider_status"] == 600:
        return "confirmed"
    return "review"
