"""Staged host-only native logistics event reconciler; no scheduler or POST."""
import time
import re
import unicodedata
from plan_event import plan_event
from project_order import request_id
from verify_event import decode_event, exact_id, reject_test_marker
from shop_scope import LEGACY_SCOPE


def rider_fields(event):
    data=event["data"]
    # Never infer contact from customer fields. Missing/invalid fields clear
    # an old identity rather than attaching a prior rider to a new delivery.
    name=data.get("rider_name")
    phone=data.get("rider_phone")
    name=name.strip() if isinstance(name,str) else None
    if not name or len(name)>160 or any(unicodedata.category(ch).startswith("C") for ch in name):name=None
    phone=re.sub(r"[().\s-]","",phone) if isinstance(phone,str) else None
    if not phone or not re.fullmatch(r"\+?[0-9]{8,15}",phone):phone=None
    if data.get("delivery_status") in (170,180,190):return None,None
    return name,phone

def persist_rider(db,oid,rid,ts,partner,observed,event):
    # Optional rollout capability keeps old test doubles and installations
    # with no rider identity functional, but actual adapter writes are strict.
    if not hasattr(db,"record_rider"):return
    name,phone=rider_fields(event)
    result=db.record_rider(oid,rid,ts,partner["provider_delivery_status"],
                         partner["provider_order_status"],observed,name,phone)
    if result not in ("advance","duplicate","stale"):
        raise RuntimeError("rider_persistence_unconfirmed")

def reconcile_partner(row, db, reader, *, enabled=False, clock=time.time, scope=LEGACY_SCOPE):
    if enabled is not True or db.partner_enabled() is not True:
        return {"status": "disabled"}
    if any(getattr(x,"scope",LEGACY_SCOPE)!=scope for x in (db,reader)):
        raise ValueError("adapter_scope")
    if row.get("event_type") not in ("deliveryStatus","orderFinish"):
        return {"status": "unsupported"}
    event = decode_event(row["payload"])
    reject_test_marker(event)
    reject_test_marker(event["data"])
    ts = row.get("provider_timestamp")
    if type(ts) is not int or not 0 < ts <= 253402300799 or event.get("timestamp") != ts:
        raise ValueError("event_timestamp")
    oid = exact_id(row["order_id"])
    rid = request_id(oid,scope=scope)
    started = clock()
    plan = plan_event(row, reader,scope=scope)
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
    if result in ("advance","duplicate","stale"):
        persist_rider(db,oid,rid,ts,partner,int(observed),event)
    return {"status": result}


def reconcile_queue(inbox, db, reader, *, clock=time.time, scope=LEGACY_SCOPE):
    if any(getattr(x,'scope',LEGACY_SCOPE)!=scope for x in (inbox,db,reader)):
        raise ValueError('adapter_scope')
    row = inbox.pending_partner()
    if row is None:
        return {"status": "empty"}
    try:
        result = reconcile_partner(row, db, reader, enabled=True, clock=clock,scope=scope)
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
    elif status=="not_admitted" and type(row.get("received_at")) is int and clock()-row["received_at"]>=900:
        # Quarantine old unmatched events, never delete them. If admission is
        # recovered later, the periodic native recovery still reads originals.
        if not inbox.finish_partner(digest,"review"):
            raise RuntimeError("unmatched_review_unconfirmed")
        return {"status":"review"}
    elif status in ("deferred", "not_admitted", "disabled"):
        if not inbox.defer_partner(digest):
            raise RuntimeError("partner_retry_unconfirmed")
    else:
        raise ValueError("unsupported_partner_disposition")
    return result
