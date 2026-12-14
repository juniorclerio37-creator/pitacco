"""Historical evidence for a missing, already completed 99Food order.

Never send a provider mutation, create a delivery, schedule a print, record
payment as received or reopen an order. Keep original and current financial
observations separate: completion can legitimately change collection fields.
"""
import hashlib
from direct_financial_evidence import finance_snapshot,PRICE_FIELDS,FEE_FIELDS
from operational_admission import operational_detail
from project_order import request_id
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID,decode_event,exact_id,reject_test_marker

def historical_candidate(row,first,second,*,now):
    if (row.get("app_id"),row.get("app_shop_id"),row.get("shop_id"),row.get("event_type"))!=(APP_ID,APP_SHOP_ID,SHOP_ID,"orderNew"):
        raise ValueError("event_scope")
    raw=row.get("payload");digest=row.get("body_sha256")
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=digest:
        raise ValueError("event_integrity")
    event=decode_event(raw);reject_test_marker(event)
    ts=event.get("timestamp")
    if type(ts) is not int or ts!=row.get("provider_timestamp") or not now-86400<=ts<=now+30:
        raise ValueError("event_timestamp")
    oid=exact_id(row.get("order_id"))
    if event.get("type")!="orderNew" or exact_id(event.get("app_id"))!=APP_ID or event.get("app_shop_id")!=APP_SHOP_ID or exact_id(event["data"].get("order_id"))!=oid:
        raise ValueError("event_scope")
    original=operational_detail({"errno":0,"data":event["data"]},oid)
    a=operational_detail(first,oid);b=operational_detail(second,oid)
    if original["status"]!=100 or a["status"]!=600 or b["status"]!=600 or a!=b:
        raise ValueError("completed_state_not_verified")
    # Item refunds may differ after completion; preserve the final list and
    # original list separately, never derive a new charge from either.
    for k in ("order_id","order_index","mode"):
        if original[k]!=a[k]:raise ValueError("historical_identity_changed")
    x,y,z=[finance_snapshot(d) for d in (event["data"],first["data"],second["data"])]
    def stable(a,b):
        return a if a is not None and a==b else None
    final={"amounts":{k:stable(y["amounts"][k],z["amounts"][k]) for k in PRICE_FIELDS},
           "fees":{k:stable(y["fees"][k],z["fees"][k]) for k in FEE_FIELDS},
           **{k:stable(y[k],z[k]) for k in ("payment_method","payment_channel","payment_time","change_for")}}
    return {"store_id":APP_SHOP_ID,"provider_order_id":oid,"request_id":request_id(oid),
            "event_digest":digest,"event_timestamp":ts,"observed_epoch":int(now),
            "provider_status":600,"mode":a["mode"],"display_number":str(a["order_index"]),
            "original_items":original["items"],"final_items":a["items"],
            "original_finance_cents":x,"final_finance_cents":final,
            "merchant_settlement_cents":None,
            "historical_only":True,"reopen_allowed":False,"print_allowed":False,
            "courier_assignment_allowed":False,"collection_authorized":False,
            "accounting_authorized":False,"database_write_allowed":False}
