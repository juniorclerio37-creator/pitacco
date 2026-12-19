"""Independent operational projection for 99Food orders.

Only trusted, authenticated inbox rows and official provider detail are inputs.
This module deliberately does not authorize accounting, collection, provider
mutations or database insertion. The existing financial projection is separate.
"""
import hashlib
from project_order import field, obj, integer, request_id, MODES
from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID, decode_event, exact_id, reject_test_marker

def items_operational(values,depth=0,budget=None):
    if budget is None:budget=[2000]
    if depth>8 or not isinstance(values,list) or len(values)>500:
        raise ValueError("invalid_operational_items")
    result=[]
    for value in values:
        budget[0]-=1
        if budget[0]<0:raise ValueError("item_budget")
        x=obj(value,"item")
        name=x.get("name")
        if not isinstance(name,str) or not name.strip() or len(name)>500:
            raise ValueError("invalid_item_name")
        qty=integer(x.get("amount"),"quantity",1,10000)
        refunded=integer(x.get("submit_refund_amount",0),"refund_quantity",0,qty)
        result.append({"name":name,"quantity":qty,"refunded_quantity":refunded,
            "modifiers":items_operational(x.get("sub_item_list",[]),depth+1,budget)})
    return result

def operational_detail(response,oid):
    r=obj(response,"response")
    if type(r.get("errno")) is not int or r["errno"]!=0:
        raise ValueError("provider_error")
    d=obj(r.get("data"),"data")
    i=obj(d.get("order_info",{}),"order_info")
    reject_test_marker(d);reject_test_marker(i)
    if exact_id(field(d,i,"order_id"))!=exact_id(oid):
        raise ValueError("order_scope")
    shop=obj(field(d,i,"shop"),"shop")
    if exact_id(shop.get("shop_id"))!=SHOP_ID or shop.get("app_shop_id")!=APP_SHOP_ID:
        raise ValueError("shop_scope")
    if field(d,i,"country")!="BR":raise ValueError("country_scope")
    status=integer(field(d,i,"status"),"status")
    mode=MODES.get((integer(field(d,i,"delivery_type"),"delivery_type"),
                    integer(field(d,i,"fulfillment_mode"),"fulfillment_mode")))
    if mode is None:raise ValueError("unknown_mode")
    items=items_operational(field(d,i,"order_items"))
    if not items:raise ValueError("empty_items")
    return {"order_id":exact_id(oid),"order_index":integer(field(d,i,"order_index"),"order_index",1,999999999999),
            "mode":mode,"status":status,"items":items}

def verified_operational_candidate(row,first,second,*,now):
    if (row.get("app_id"),row.get("app_shop_id"),row.get("shop_id"),row.get("event_type"))!=(APP_ID,APP_SHOP_ID,SHOP_ID,"orderNew"):
        raise ValueError("event_scope")
    raw=row.get("payload")
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=row.get("body_sha256"):
        raise ValueError("event_integrity")
    e=decode_event(raw);reject_test_marker(e)
    ts=e.get("timestamp")
    if type(ts) is not int or ts!=row.get("provider_timestamp") or not now-86400<=ts<=now+30:
        raise ValueError("event_timestamp")
    oid=exact_id(row.get("order_id"))
    if exact_id(e.get("app_id"))!=APP_ID or e.get("app_shop_id")!=APP_SHOP_ID or e.get("type")!="orderNew" or exact_id(e["data"].get("order_id"))!=oid:
        raise ValueError("event_scope")
    original=operational_detail({"errno":0,"data":e["data"]},oid)
    a=operational_detail(first,oid);b=operational_detail(second,oid)
    if original["status"]!=100 or a["status"] not in (100,200) or a!=b:
        raise ValueError("operational_state")
    if a["status"]==100 and now-ts>250:
        raise ValueError("expired_new")
    for k in ("order_id","order_index","mode","items"):
        if a[k]!=original[k]:raise ValueError("operational_conflict")
    return {"request_id":request_id(oid),"event_digest":row["body_sha256"],
            "event_timestamp":ts,"operational":a,
            "finance_state":"unverified","collection_allowed":False,
            "accounting_allowed":False,"provider_write_allowed":False,
            "database_write_allowed":False}
