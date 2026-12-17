"""Reconcile a durable production cancellation event with fresh official detail.

Not scheduled or connected to the receiver. The host must supply an inbox row
and a private database adapter; no provider POST or refund is possible here.
The caller must retain pending rows until a confirmed database disposition.
"""
import time
from plan_event import plan_event
from project_order import CANCELLED, request_id
from verify_event import decode_event, exact_id, reject_test_marker
from shop_scope import LEGACY_SCOPE


def reconcile(row, db, reader, *, enabled=False, clock=time.time, scope=LEGACY_SCOPE):
    if enabled is not True or db.admission_enabled() is not True:
        return {"status": "disabled"}
    if any(getattr(x,"scope",LEGACY_SCOPE)!=scope for x in (db,reader)):
        raise ValueError("adapter_scope")
    if row.get("event_type") != "orderCancel":
        return {"status": "unsupported"}
    event = decode_event(row["payload"])
    reject_test_marker(event)
    reject_test_marker(event["data"])
    if (type(row.get("provider_timestamp")) is not int
            or event.get("timestamp") != row["provider_timestamp"]):
        raise ValueError("event_timestamp")
    oid = exact_id(row["order_id"])
    # Validate integrity/scope and obtain fresh official detail. The callback
    # itself is never proof of cancellation, even when its signature is valid.
    started = clock()
    plan = plan_event(row, reader,scope=scope)
    observed = clock()
    if not 0 <= observed - started <= 25:
        return {"status": "deferred"}
    p = plan["projection"]
    if p["mode"] not in ("own","platform"):
        return {"status": "review"}
    if p["provider_status"] not in CANCELLED:
        return {"status": "deferred"}
    rid = request_id(oid,scope=scope)
    if db.admitted(oid, rid) is not True:
        return {"status": "deferred"}
    result = db.reconcile_cancel(oid, rid, p["provider_status"], int(observed))
    status = result.get("status")
    if status in ("cancelled", "duplicate"):
        return {"status": status}
    # A race with another action, a cutover, or a missing order must not
    # acknowledge a local cancellation. Keep the durable event for recovery.
    return {"status": "review" if status == "review" else "deferred"}
