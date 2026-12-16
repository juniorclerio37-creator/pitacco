"""Production admission coordinator for the disabled first pilot.

The only mutation dependency is the private transactional admission function.
The caller owns authentication, encrypted storage, durable retry handling and
the operator-controlled enablement flag. No provider POST or ACK occurs here.
"""
import hashlib
import json
import time

from verify_event import exact_id, decode_event
from shop_scope import LEGACY_SCOPE
from pitacco_receipt import prepare_receipt
from platform_receipt import prepare_platform_receipt
from project_order import project


def process_new_order(row, reader, admit, *, enabled=False, now=time.time, scope=LEGACY_SCOPE):
    if enabled is not True:
        return {"status":"disabled"}
    if getattr(reader,"scope",LEGACY_SCOPE)!=scope:
        raise ValueError("reader_scope")
    if (row.get("app_id"),row.get("app_shop_id"),row.get("shop_id"))!=scope.provider_identity:
        raise ValueError("event_scope")
    if row.get("event_type")!="orderNew":
        return {"status":"not_new"}
    raw=row.get("payload")
    digest=row.get("body_sha256")
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=digest:
        raise ValueError("event_integrity")
    e=decode_event(raw)
    ts=e.get("timestamp")
    if type(ts) is not int or ts!=row.get("provider_timestamp"):
        raise ValueError("event_timestamp")
    if ts>now()+30 or now()-ts>250:
        return {"status":"expired"}
    oid=exact_id(row.get("order_id"))
    if (exact_id(e.get("app_id"))!=scope.app_id or e.get("app_shop_id")!=scope.app_shop_id
        or e.get("type")!="orderNew" or exact_id(e["data"]["order_id"])!=oid):
        raise ValueError("event_scope")
    # A signed event is only a trigger. Fresh detail is authoritative.
    def prepare(detail):
        if project(detail,oid,scope=scope)["mode"]=="platform":
            return prepare_platform_receipt(detail,oid,raw,scope=scope)
        return prepare_receipt(detail,oid,scope=scope)
    first_detail=reader.detail(oid)
    candidate=prepare(first_detail)
    if candidate["review"] or candidate["receipt"] is None:
        return {"status":"review","reason":"receipt_not_verified"}
    if candidate["receipt"]["provider_status"]!=100:
        return {"status":"review","reason":"not_new"}
    second_detail=reader.detail(oid)
    fresh=prepare(second_detail)
    if fresh!=candidate:
        return {"status":"review","reason":"provider_detail_changed"}
    if now()-ts>250:
        return {"status":"expired"}
    if scope!=LEGACY_SCOPE and candidate["receipt"].get("logistics")=="loja":
        from scoped_customer_contact import contact_from_detail
        phone=contact_from_detail(first_detail)
        if phone is not None and phone==contact_from_detail(second_detail):
            candidate["receipt"]["customer_phone"]=phone
    result=admit(scope.store_id,candidate["request_id"],digest,ts,candidate["receipt"])
    if not isinstance(result,dict) or result.get("status") not in ("admitted","duplicate"):
        raise ValueError("admission_unconfirmed")
    return {"status":result["status"]}
