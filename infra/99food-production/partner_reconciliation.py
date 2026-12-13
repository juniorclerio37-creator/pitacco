"""Staged host-only native logistics event reconciler; no scheduler or POST."""
import time
from plan_event import plan_event
from project_order import request_id
from verify_event import decode_event, exact_id, reject_test_marker


def reconcile_partner(row, db, reader, *, enabled=False, clock=time.time):
    if enabled is not True or db.partner_enabled() is not True:
        return {"status": "disabled"}
    if row.get("event_type") not in ("deliveryStatus","orderFinish"):
        return {"status": "unsupported"}
    event = decode_event(row["payload"])
    reject_test_marker(event)
    reject_test_marker(event["data"])
    ts = row.get("provider_timestamp")
    if type(ts) is not int or not 0 < ts <= 253402300799 or event.get("timestamp") != ts:
        raise ValueError("event_timestamp")
    oid = exact_id(row["order_id"])
    rid = request_id(oid)
    started = clock()
    plan = plan_event(row, reader)
    observed = clock()
    if not 0 <= observed - started <= 25:
        return {"status": "deferred"}
    if row["event_type"]=="orderFinish":
        p=plan["projection"]
        if p["mode"]!="platform":
            return {"status":"not_partner"}
        if p["provider_status"]!=600:
            return {"status":"deferred"}
        if db.admitted(oid,rid) is not True:
            return {"status":"not_admitted"}
        result=db.complete_native(oid,rid,ts,int(observed))
        if result not in ("advance","duplicate","review","disabled","not_admitted"):
            raise ValueError("partner_completion_unconfirmed")
        return {"status":result}
    partner = plan["partner_logistics"]
    if partner is None:
        return {"status": "not_partner"}
    if db.admitted(oid, rid) is not True:
        return {"status": "not_admitted"}
    result = db.record_partner(oid, rid, ts, partner["provider_delivery_status"],
                               partner["provider_order_status"], int(observed))
    if result not in ("advance", "duplicate", "stale", "review", "disabled", "not_admitted"):
        raise ValueError("partner_commit_unconfirmed")
    return {"status": result}


def reconcile_queue(inbox, db, reader, *, clock=time.time):
    row = inbox.pending_partner()
    if row is None:
        return {"status": "empty"}
    try:
        result = reconcile_partner(row, db, reader, enabled=True, clock=clock)
    except (RuntimeError, OSError, TimeoutError):
        if not inbox.defer_partner(row["body_sha256"]):
            raise RuntimeError("retry_unconfirmed")
        return {"status":"deferred"}
    except ValueError:
        if not inbox.finish_partner(row["body_sha256"],"review"):
            raise RuntimeError("review_unconfirmed")
        return {"status":"review"}
    status = result["status"]
    digest = row["body_sha256"]
    if status in ("advance", "duplicate", "stale", "not_partner", "review"):
        if not inbox.finish_partner(digest, "review" if status == "review" else "done"):
            raise RuntimeError("partner_disposition_unconfirmed")
    elif status in ("deferred", "not_admitted", "disabled"):
        if not inbox.defer_partner(digest):
            raise RuntimeError("partner_retry_unconfirmed")
    else:
        raise ValueError("unsupported_partner_disposition")
    return result
