"""Construct a completed-history posting candidate from preserved evidence.

Only the narrow case of an originally verified online payment, unchanged
items, no refunds and no contradictory final financial evidence qualifies.
The live legacy projector remains the authority for the original receipt.
No database mutation, merchant settlement inference or courier payment.
"""
import copy
import hashlib
from direct_financial_evidence import finance_snapshot
from operational_admission import operational_detail
from project_order import request_id
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID,decode_event,exact_id,reject_test_marker

def prepare_historical_post(journal,row,prepare_own,prepare_platform):
    e=journal.get("evidence")
    if not isinstance(e,dict) or journal.get("state")!="captured":
        raise ValueError("history_state")
    oid=exact_id(journal.get("provider_order_id"))
    digest=journal.get("event_digest")
    req=request_id(oid)
    ts=journal.get("event_timestamp")
    if (journal.get("store_id"),journal.get("request_id"))!=(APP_SHOP_ID,req):
        raise ValueError("history_scope")
    if (e.get("store_id"),e.get("provider_order_id"),e.get("request_id"),e.get("event_digest"),e.get("event_timestamp"))!=(APP_SHOP_ID,oid,req,digest,ts):
        raise ValueError("history_identity")
    if e.get("provider_status")!=600 or e.get("historical_only") is not True or any(e.get(k) is not False for k in (
        "reopen_allowed","print_allowed","courier_assignment_allowed","collection_authorized","accounting_authorized","database_write_allowed")):
        raise ValueError("history_authority")
    raw=row.get("payload")
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=digest or row.get("body_sha256")!=digest:
        raise ValueError("event_integrity")
    if (row.get("app_id"),row.get("app_shop_id"),row.get("shop_id"),row.get("event_type"),row.get("order_id"),row.get("provider_timestamp"))!=(APP_ID,APP_SHOP_ID,SHOP_ID,"orderNew",oid,ts):
        raise ValueError("event_scope")
    event=decode_event(raw);reject_test_marker(event)
    if event.get("type")!="orderNew" or exact_id(event.get("app_id"))!=APP_ID or event.get("app_shop_id")!=APP_SHOP_ID or event.get("timestamp")!=ts or exact_id(event["data"].get("order_id"))!=oid:
        raise ValueError("event_scope")
    original={"errno":0,"data":event["data"]}
    op=operational_detail(original,oid)
    if op["status"]!=100 or op["mode"] not in ("own","platform") or op["mode"]!=e.get("mode") or str(op["order_index"])!=e.get("display_number"):
        raise ValueError("history_order_identity")
    def no_refunds(items):
        return all(x["refunded_quantity"]==0 and no_refunds(x["modifiers"]) for x in items)
    if op["items"]!=e.get("original_items") or op["items"]!=e.get("final_items") or not no_refunds(op["items"]):
        raise ValueError("history_items_changed")
    a=finance_snapshot(event["data"])
    b=e.get("final_finance_cents")
    if a!=e.get("original_finance_cents") or not isinstance(b,dict):
        raise ValueError("history_finance_identity")
    if a["payment_method"]!=1 or b.get("payment_method")!=1 or a["payment_channel"]!=b.get("payment_channel") or a["payment_time"]!=b.get("payment_time") or type(a["payment_time"]) is not int or a["payment_time"]<=0:
        raise ValueError("history_payment_unverified")
    for sample in (a,b):
        if sample["amounts"].get("refund_price")!=0 or sample["amounts"].get("in_sale_refund_to_c_fee") not in (None,0):
            raise ValueError("history_refund")
    for group in ("amounts","fees"):
        for key,original_value in a[group].items():
            final_value=b[group].get(key)
            if original_value is not None and final_value is not None and original_value!=final_value:
                raise ValueError("history_financial_change")
    fn=prepare_own if op["mode"]=="own" else prepare_platform
    result=fn(original,oid,raw)
    r=result.get("receipt")
    if result.get("review") or not isinstance(r,dict) or result.get("request_id")!=req:
        raise ValueError("original_receipt_not_verified")
    if (r.get("source"),r.get("environment"),r.get("external_order_id"),r.get("provider_status"),r.get("logistics"))!=("99food","production",oid,100,{"own":"loja","platform":"marketplace"}[op["mode"]]):
        raise ValueError("receipt_scope")
    if r.get("provider_payment_review") is not False or r.get("provider_settlement_unverified") is not True or r.get("payment_status")!="paid" or r.get("payment_online") is not True or r.get("payment") not in ("PIX","ONLINE") or r.get("amount_to_collect")!=0 or r.get("collect_on_delivery") is not False or r.get("payment_on_delivery") is not False:
        raise ValueError("receipt_payment")
    r=copy.deepcopy(r)
    # An already completed historical record has no operational need for a
    # callable customer phone, map destination or delivery-code evidence.
    for key in ("customer_phone","customerPhone","customer_virtual_phone","customer_locator","provider_dispatch","change_for"):
        r.pop(key,None)
    r.update(provider_status=600,provider_historical_recovery=True,
             provider_historical_event_epoch=ts,
             provider_historical_observed_epoch=e["observed_epoch"],
             provider_settlement_unverified=True)
    return {"store_id":APP_SHOP_ID,"request_id":req,"event_digest":digest,"provider_order_id":oid,
            "receipt":r,"created_epoch":ts,"status":"accepted","preparation_status":"completed",
            "financial_posting_authorized":False,"database_write_allowed":False}
