"""Read-only reconciliation of an already admitted order.

A missing original amount may be filled by two agreeing official reads;
an explicit conflicting original amount is never silently overwritten.
Collection evidence is independent of promotions and merchant settlement.
No database write or provider action is authorized by this module.
"""
import hashlib
from direct_financial_evidence import PRICE_FIELDS,FEE_FIELDS,finance_snapshot,cents
from project_order import field
from operational_admission import operational_detail
from project_order import request_id, OFFLINE_CHANNELS
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID,decode_event,exact_id,reject_test_marker

def agreed(original,a,b):
    if a is None or a!=b:return None
    if original is not None and original!=a:return None
    return a

def checked_snapshot(data):
    # Missing is not the same as malformed or contradictory. Do not allow
    # the tolerant operational projection to erase a financial conflict.
    info=data.get("order_info",{})
    price=field(data,info,"price",False)
    if price is not None and not isinstance(price,dict):
        raise ValueError("financial_price_invalid")
    price=price or {}
    fees=price.get("others_fees")
    if fees is not None and not isinstance(fees,dict):
        raise ValueError("financial_fees_invalid")
    fees=fees or {}
    for group,keys in ((price,PRICE_FIELDS),(fees,FEE_FIELDS)):
        for key in keys:
            value=group.get(key)
            if value is not None and cents(value) is None:
                raise ValueError("financial_amount_invalid")
    for key in ("pay_method","pay_channel","pay_time","change_for"):
        value=field(data,info,key,False)
        if value is not None and cents(value) is None:
            raise ValueError("financial_payment_invalid")
    return finance_snapshot(data)

def reconciliation_evidence(admission,row,first,second,*,now):
    if (row.get("app_id"),row.get("app_shop_id"),row.get("shop_id"),row.get("event_type"))!=(APP_ID,APP_SHOP_ID,SHOP_ID,"orderNew"):
        raise ValueError("event_scope")
    oid=exact_id(row.get("order_id"))
    raw=row.get("payload");digest=row.get("body_sha256")
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=digest:
        raise ValueError("event_integrity")
    if (admission.get("store_id"),admission.get("provider_order_id"),admission.get("request_id"),admission.get("event_digest"))!=(APP_SHOP_ID,oid,request_id(oid),digest):
        raise ValueError("admission_scope")
    event=decode_event(raw);reject_test_marker(event)
    ts=event.get("timestamp")
    if type(ts) is not int or ts!=row.get("provider_timestamp") or ts<=0 or ts>now+30:
        raise ValueError("event_timestamp")
    if event.get("type")!="orderNew" or exact_id(event.get("app_id"))!=APP_ID or event.get("app_shop_id")!=APP_SHOP_ID or exact_id(event["data"].get("order_id"))!=oid:
        raise ValueError("event_scope")
    original=operational_detail({"errno":0,"data":event["data"]},oid)
    a=operational_detail(first,oid);b=operational_detail(second,oid)
    if original["status"]!=100 or a!=b or a["status"] not in (100,200,400,500,600):
        raise ValueError("operational_state")
    for k in ("order_id","order_index","mode","items"):
        if original[k]!=a[k]:raise ValueError("operational_conflict")
    def no_refunds(items):
        return all(x["refunded_quantity"]==0 and no_refunds(x["modifiers"]) for x in items)
    if not no_refunds(a["items"]):raise ValueError("refund_requires_reconciliation")
    x,y,z=[checked_snapshot(d) for d in (event["data"],first["data"],second["data"])]
    def group(key,fields):
        return {k:agreed(x[key][k],y[key][k],z[key][k]) for k in fields}
    amounts=group("amounts",PRICE_FIELDS);fees=group("fees",FEE_FIELDS)
    method,channel,pay_time,change=(agreed(x[k],y[k],z[k]) for k in ("payment_method","payment_channel","payment_time","change_for"))
    mode=a["mode"]; collection=amounts["customer_need_paying_money"] if mode=="own" else amounts["shop_paid_money"] if mode=="platform" else None
    payment={"state":"unknown","method":None,"channel":channel,"collection_cents":None,
             "collection_from":None,"change_for_cents":None}
    # An actual zero must be explicit; no paid inference from a zero total.
    # No customer collection is inferred from real_pay_price or store proceeds.
    if amounts["refund_price"]==0 and mode in ("own","platform"):
        if method==1 and type(channel) is int and channel>0 and collection==0 and type(pay_time) is int and 1000000000<=pay_time<=now+30:
            payment.update(state="paid",method="PIX" if channel in (212,280) else "ONLINE",collection_cents=0)
        elif method==2 and channel in OFFLINE_CHANNELS and collection is not None and collection>0:
            # Offline payment timestamp can be absent, zero, or a matching
            # provider timestamp; the explicit method controls collection.
            times=[v["payment_time"] for v in (x,y,z)]
            positive=[v for v in times if v not in (None,0)]
            valid_time=not positive or (pay_time is not None and 1000000000<=pay_time<=now+30)
            change_values=[v["change_for"] for v in (x,y,z)]
            has_change=any(v not in (None,0) for v in change_values)
            # Conflicting explicit change amounts must not disappear into None.
            change_ok=(not has_change and change in (None,0)) or (
                change is not None and channel==153 and change>=collection)
            if valid_time and change_ok:
                payment.update(state="collect",method="CASH" if channel==153 else "card_on_delivery",
                               collection_cents=collection,collection_from="customer" if mode=="own" else "platform_courier",
                               change_for_cents=change if channel==153 else None)
    return {"request_id":request_id(oid),"event_digest":digest,"observed_epoch":int(now),
            "provider_status":a["status"],"amounts_cents":amounts,"fees_cents":fees,
            "payment_evidence":payment,"merchant_settlement_cents":None,
            "collection_authorized":False,"accounting_authorized":False,"database_write_allowed":False}
