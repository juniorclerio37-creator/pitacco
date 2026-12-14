"""Intake coordinator: verified operational orders never require merchant review.

The normal admission remains first choice. A separate, explicitly provisioned
transactional RPC handles verified orders whose financial projection is not yet
available. No fallback after ambiguous database writes. No provider mutations.
This module is not wired into the deployed worker until the DB contract exists.
"""
import time
from operational_receipt import prepare_operational_receipt
from project_order import request_id
from verify_event import APP_SHOP_ID, exact_id

def process_direct_order(row,reader,db,legacy,*,enabled=False,now=time.time):
    if enabled is not True or db.admission_enabled() is not True:
        return {"status":"disabled"}
    oid=exact_id(row.get("order_id"))
    # Independently authenticate the scope and immutable original, even if
    # the legacy projection rejects a new financial format.
    # A database error is an uncertain write: check deduplication next tick.
    attempted=False
    last_detail=None
    def tracked_admit(*args):
        nonlocal attempted
        attempted=True
        return db.admit(*args)
    class ObservedReader:
        def detail(self,oid):
            nonlocal last_detail
            last_detail=reader.detail(oid)
            return last_detail
    try:
        result=legacy(row,ObservedReader(),tracked_admit,enabled=True,now=now,recover_accepted=True)
    except RuntimeError:
        return {"status":"retry","reason":"legacy_write_unconfirmed"}
    except ValueError:
        if attempted:
            return {"status":"retry","reason":"legacy_write_unconfirmed"}
        result={"status":"review"}
    if result.get("status") in ("admitted","duplicate","disabled","not_new"):
        return {"status":result["status"]}
    if attempted:
        return {"status":"retry","reason":"legacy_write_unconfirmed"}
    if result.get("status") not in ("review","expired"):
        return {"status":"retry","reason":"legacy_result_unconfirmed"}
    if db.admitted(oid,request_id(oid)) is True:
        return {"status":"duplicate"}
    if db.operational_admission_enabled() is not True:
        return {"status":"retry","reason":"operational_rpc_unavailable"}
    try:
        first=last_detail if last_detail is not None else reader.detail(oid)
        second=reader.detail(oid)
        observed=int(now())
        staged=prepare_operational_receipt(row,first,second,now=observed)
    except ValueError:
        # No guessed identity, status, address or item data. Retry by system,
        # never expose a financial-release task to the merchant.
        return {"status":"retry","reason":"operational_evidence_unconfirmed"}
    except RuntimeError:
        return {"status":"retry","reason":"official_read_unconfirmed"}
    receipt=staged["receipt"]
    if receipt["provider_status"]==200:
        receipt["provider_recovery_observed_epoch"]=observed
    try:
        result=db.admit_operational(APP_SHOP_ID,staged["request_id"],
            staged["event_digest"],staged["event_timestamp"],receipt)
    except (RuntimeError,ValueError):
        return {"status":"retry","reason":"operational_write_unconfirmed"}
    if not isinstance(result,dict) or result.get("status") not in ("admitted","duplicate"):
        return {"status":"retry","reason":"operational_write_unconfirmed"}
    return {"status":result["status"]}
