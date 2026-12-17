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
from pitacco_receipt import prepare_receipt,prepare_verified_own
from platform_receipt import prepare_platform_receipt,prepare_verified_platform
from project_order import project
from scoped_financial_omission import complete_missing_finance


def process_new_order(row, reader, admit, *, enabled=False, now=time.time, scope=LEGACY_SCOPE, recover_accepted=False):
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
    if ts>now()+30 or now()-ts>(86400 if scope!=LEGACY_SCOPE and recover_accepted else 250):
        return {"status":"expired"}
    oid=exact_id(row.get("order_id"))
    if (exact_id(e.get("app_id"))!=scope.app_id or e.get("app_shop_id")!=scope.app_shop_id
        or e.get("type")!="orderNew" or exact_id(e["data"]["order_id"])!=oid):
        raise ValueError("event_scope")
    # A signed event is only a trigger. Fresh detail is authoritative.
    def prepare(detail):
        p=project(detail,oid,scope=scope)
        if p["mode"]=="platform":
            if scope!=LEGACY_SCOPE:return prepare_verified_platform(detail,oid,raw,scope=scope)
            return prepare_platform_receipt(detail,oid,raw,scope=scope)
        if p["mode"]=="own" and scope!=LEGACY_SCOPE:
            if p["provider_status"]==100:
                simple=prepare_receipt(detail,oid,scope=scope)
                if simple["receipt"] is not None and not simple["review"]:return simple
            return prepare_verified_own(detail,oid,raw,scope=scope)
        return prepare_receipt(detail,oid,scope=scope)
    first_detail=reader.detail(oid)
    candidate=prepare(first_detail)
    # As in the deployed v4, restore only allowlisted omitted amounts from
    # the authenticated original. Both observations must still pass the
    # existing strict receipt validator; never replace explicit amounts.
    enriched=False
    if scope!=LEGACY_SCOPE and (candidate["review"] or candidate["receipt"] is None):
        try:
            restored=complete_missing_finance(row,first_detail,now=int(now()),scope=scope)
        except ValueError:
            pass
        else:
            candidate=prepare(restored)
            enriched=True
    if candidate["review"] or candidate["receipt"] is None:
        return {"status":"review","reason":"receipt_not_verified"}
    status=candidate["receipt"]["provider_status"]
    recovered=(scope!=LEGACY_SCOPE and recover_accepted and status==200 and
        (candidate["receipt"].get("provider_verified_own") is True or candidate["receipt"].get("provider_verified_platform") is True))
    if status!=100 and not recovered:
        return {"status":"review","reason":"not_new"}
    if status==100 and now()-ts>250:return {"status":"expired"}
    second_detail=reader.detail(oid)
    fresh=prepare(complete_missing_finance(row,second_detail,now=int(now()),scope=scope) if enriched else second_detail)
    if fresh!=candidate:
        return {"status":"review","reason":"provider_detail_changed"}
    observed=int(now())
    if observed-ts>(86400 if recovered else 250):
        return {"status":"expired"}
    if recovered:
        candidate["receipt"]["provider_recovery_observed_epoch"]=observed
    if scope!=LEGACY_SCOPE and candidate["receipt"].get("logistics")=="loja":
        from scoped_customer_contact import contact_from_detail
        phone=contact_from_detail(first_detail)
        if phone is not None and phone==contact_from_detail(second_detail):
            candidate["receipt"]["customer_phone"]=phone
    result=admit(scope.store_id,candidate["request_id"],digest,ts,candidate["receipt"])
    if not isinstance(result,dict) or result.get("status") not in ("admitted","duplicate"):
        raise ValueError("admission_unconfirmed")
    return {"status":result["status"]}
