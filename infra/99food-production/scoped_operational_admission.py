"""Secondary operational admission and bounded recovery from signed inbox events.

No provider writes; two fresh reads must agree on order identity and content.
Unknown financial amounts are left absent, never guessed. Primary is unchanged.
"""
import hashlib
import math
import time
from project_order import field, obj, integer, request_id, MODES, CANCELLED
from verify_event import decode_event,exact_id,reject_test_marker
from pitacco_receipt import text
from scoped_payment_evidence import operational_detail
from scoped_customer_contact import real_customer_phone
from shop_scope import ShopScope

def operational_receipt(response,oid,scope):
    r=obj(response,"response")
    if type(r.get("errno")) is not int or r["errno"]!=0:raise ValueError("provider_error")
    d=obj(r.get("data"),"data"); info=obj(d.get("order_info",{}),"order_info")
    reject_test_marker(d);reject_test_marker(info)
    if exact_id(field(d,info,"order_id"))!=oid or field(d,info,"country")!="BR":raise ValueError("order_scope")
    shop=obj(field(d,info,"shop"),"shop")
    if exact_id(shop.get("shop_id"))!=scope.shop_id or shop.get("app_shop_id")!=scope.app_shop_id:raise ValueError("shop_scope")
    status=integer(field(d,info,"status"),"status")
    if status not in (100,200):
        return {"status":status,"receipt":None}
    mode=MODES.get((integer(field(d,info,"delivery_type"),"delivery_type"),integer(field(d,info,"fulfillment_mode"),"fulfillment_mode")))
    if mode not in ("own","platform","pickup"):raise ValueError("delivery_mode")
    index=str(integer(field(d,info,"order_index"),"order_index",1,999999999999))
    items=field(d,info,"order_items")
    if not isinstance(items,list) or not 1<=len(items)<=500:raise ValueError("items")
    mapped=operational_detail(response,oid,scope)["items"]
    address=field(d,info,"receive_address",False) or {}
    if not isinstance(address,dict):raise ValueError("address")
    full=text(address.get("formatted_address") or address.get("poi_address"))
    receipt=dict(source="99food",environment="production",is_test=False,test=False,provider_sandbox=False,
        provider_app_id=scope.app_id,provider_app_shop_id=scope.app_shop_id,provider_shop_id=scope.shop_id,
        external_order_id=oid,external_order_number=index,display_number=index,provider_status=status,
        logistics={"own":"loja","platform":"marketplace","pickup":"retirada"}[mode],
        customer=text(address.get("first_name")) or text(address.get("name")),
        items=mapped,provider_operational_verified=True,provider_finance_state="unreconciled",
        provider_payment_review=True,provider_settlement_unverified=True,payment_status="unknown")
    if mode=="own":
        lat=address.get("poi_lat");lng=address.get("poi_lng")
        if not full or full.casefold()=="privacy protection" or type(lat) not in (int,float) or type(lng) not in (int,float) or not math.isfinite(lat) or not math.isfinite(lng) or not -34<=lat<=6 or not -74<=lng<=-28 or address.get("coordinate_type")!="wgs84" or (float(lat).is_integer() and float(lng).is_integer()):
            raise ValueError("own_destination_review")
        receipt.update(address=full,provider_dispatch=dict(latitude=lat,longitude=lng),
            customer_virtual_phone=text(address.get("virtual_phone_number"),80),customer_locator=text(address.get("locator"),80))
        phone=real_customer_phone(address)
        if phone is not None:receipt["customer_phone"]=phone
    return {"status":status,"receipt":receipt}

def stable_items(items,original,first,second):
    # Identity/nesting is already checked. Only explicit identical prices
    # in all three observations are copied, never a guessed zero.
    def stable_amount(*values):
        v=values[0]
        return v/100 if type(v) is int and 0<=v<=10**12 and all(type(x) is int and x==v for x in values) else None
    rows=[]
    for item,a,b,c in zip(items,original,first,second):
        result=dict(item)
        result.update(unit_price=stable_amount(a.get("sku_price"),b.get("sku_price"),c.get("sku_price")),
                      total=stable_amount(a.get("total_price"),b.get("total_price"),c.get("total_price")),
                      provider_customer_paid=stable_amount(a.get("real_price"),b.get("real_price"),c.get("real_price")),
                      modifiers=stable_items(item["modifiers"],a.get("sub_item_list",[]),b.get("sub_item_list",[]),c.get("sub_item_list",[])))
        rows.append(result)
    return rows

def process(row,reader,admit,*,scope,now=time.time):
    if not isinstance(scope,ShopScope) or scope.connection_id is None or reader.scope!=scope:raise ValueError("operational_scope")
    if (row.get("app_id"),row.get("app_shop_id"),row.get("shop_id"))!=scope.provider_identity or row.get("event_type")!="orderNew":raise ValueError("event_scope")
    raw=row.get("payload");dg=row.get("body_sha256")
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=dg:raise ValueError("event_integrity")
    event=decode_event(raw);d=event["data"];reject_test_marker(event);reject_test_marker(d)
    oid=exact_id(row.get("order_id"));ts=event.get("timestamp")
    if type(ts) is not int or ts!=row.get("provider_timestamp") or exact_id(event.get("app_id"))!=scope.app_id or event.get("app_shop_id")!=scope.app_shop_id or event.get("type")!="orderNew" or exact_id(d.get("order_id"))!=oid:raise ValueError("event_binding")
    for node in (d,d.get("order_info",{})):
        obj(node,"event_order");reject_test_marker(node)
        if "order_id" in node and exact_id(node["order_id"])!=oid:raise ValueError("event_order_scope")
        if "shop" in node:
            shop=obj(node["shop"],"event_shop")
            if exact_id(shop.get("shop_id"))!=scope.shop_id or shop.get("app_shop_id")!=scope.app_shop_id:raise ValueError("event_shop_scope")
    started=now()
    if ts>started+30 or started-ts>86400:return {"status":"expired"}
    first=reader.detail(oid)
    a=operational_receipt(first,oid,scope)
    if a["status"] not in (100,200):return {"status":"review","reason":"not_operational"}
    if a["status"]==100 and started-ts>250:return {"status":"expired"}
    second=reader.detail(oid)
    b=operational_receipt(second,oid,scope)
    observed=now()
    if b["receipt"] is None:return {"status":"review","reason":"provider_detail_changed"}
    # Phone is optional and must be agreed, not an admission blocker.
    if a["receipt"].get("customer_phone")!=b["receipt"].get("customer_phone"):
        a["receipt"].pop("customer_phone",None);b["receipt"].pop("customer_phone",None)
    if a!=b or not 0<=observed-started<=25:return {"status":"review","reason":"provider_detail_changed"}
    if observed-ts>(86400 if a["status"]==200 else 250):return {"status":"expired"}
    original=operational_detail({"errno":0,"data":d},oid,scope)
    fresh=operational_detail(first,oid,scope)
    if original["status"]!=100 or any(original[k]!=fresh[k] for k in ("order_id","order_index","mode","items")):
        return {"status":"review","reason":"original_content_conflict"}
    receipt=b["receipt"]
    receipt["items"]=stable_items(fresh["items"],*(field(x,x.get("order_info",{}),"order_items") for x in (d,first["data"],second["data"])))
    if a["status"]==200:receipt=dict(receipt,provider_recovery_observed_epoch=int(observed))
    result=admit(scope.store_id,request_id(oid,scope=scope),dg,ts,receipt)
    if not isinstance(result,dict) or result.get("status") not in ("admitted","duplicate"):raise ValueError("admission_unconfirmed")
    return {"status":result["status"]}
