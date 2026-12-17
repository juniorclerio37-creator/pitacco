"""Account-bound port of historical operational payment evidence (d5821a8).
Candidate only. Never writes or sends provider mutations. Requires original signed inbox event and two official reads.
"""
import hashlib
from project_order import field,obj,integer,request_id,MODES,OFFLINE_CHANNELS
from verify_event import decode_event,exact_id,reject_test_marker
from shop_scope import ShopScope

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

def operational_detail(response,oid,scope):
    r=obj(response,"response")
    if type(r.get("errno")) is not int or r["errno"]!=0:
        raise ValueError("provider_error")
    d=obj(r.get("data"),"data")
    i=obj(d.get("order_info",{}),"order_info")
    reject_test_marker(d);reject_test_marker(i)
    if exact_id(field(d,i,"order_id"))!=exact_id(oid):
        raise ValueError("order_scope")
    shop=obj(field(d,i,"shop"),"shop")
    if exact_id(shop.get("shop_id"))!=scope.shop_id or shop.get("app_shop_id")!=scope.app_shop_id:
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

def optional_cents(v):
    if v is None:return None
    if type(v) is not int or not 0<=v<=10**12:raise ValueError("operational_payment_amount")
    return v

def snapshot(d):
    i=d.get("order_info",{})
    p=field(d,i,"price",False)
    if p is None:p={}
    if not isinstance(p,dict):raise ValueError("operational_payment_price")
    return {**{k:optional_cents(field(d,i,k,False)) for k in ("pay_method","pay_channel","pay_time","change_for")},
      **{k:optional_cents(p.get(k)) for k in ("customer_need_paying_money","shop_paid_money","real_pay_price","refund_price")}}

def operational_payment(admission,row,first,second,*,now,scope):
    if not isinstance(scope,ShopScope) or scope.connection_id is None or admission.get('connection_id')!=scope.connection_id:
        raise ValueError('payment_connection_scope')
    if (row.get("app_id"),row.get("app_shop_id"),row.get("shop_id"),row.get("event_type"))!=(scope.app_id,scope.app_shop_id,scope.shop_id,"orderNew"):
        raise ValueError("event_scope")
    oid=exact_id(row.get("order_id"));raw=row.get("payload");digest=row.get("body_sha256")
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=digest:raise ValueError("event_integrity")
    if (admission.get("store_id"),admission.get("provider_order_id"),admission.get("request_id"),admission.get("event_digest"))!=(scope.store_id,oid,request_id(oid,scope=scope),digest):
        raise ValueError("admission_scope")
    e=decode_event(raw);reject_test_marker(e);ts=e.get("timestamp")
    if type(ts) is not int or ts!=row.get("provider_timestamp") or not now-86400<=ts<=now+30:
        raise ValueError("event_timestamp")
    if e.get("type")!="orderNew" or exact_id(e.get("app_id"))!=scope.app_id or e.get("app_shop_id")!=scope.app_shop_id or exact_id(e["data"].get("order_id"))!=oid:
        raise ValueError("event_scope")
    orig=operational_detail({"errno":0,"data":e["data"]},oid,scope)
    a=operational_detail(first,oid,scope);b=operational_detail(second,oid,scope)
    if orig["status"]!=100 or a!=b or (a["status"] not in (100,200,400,500) and not (a["status"]==600 and a["mode"]=="platform")):
        raise ValueError("payment_state")
    if any(orig[k]!=a[k] for k in ("order_id","order_index","mode","items")):raise ValueError("payment_identity")
    def no_refunds(items):
        return all(x["refunded_quantity"]==0 and no_refunds(x["modifiers"]) for x in items)
    if not no_refunds(a["items"]):raise ValueError("payment_refund")
    x,y,z=[snapshot(d) for d in (e["data"],first["data"],second["data"])]
    def agree(k,*,original_if_omitted=False):
        v,w,t=x[k],y[k],z[k]
        if w!=t or (v is not None and w is not None and v!=w):raise ValueError("payment_conflict")
        if w is None and original_if_omitted:return v
        return w
    method=agree("pay_method");channel=agree("pay_channel")
    if method not in (1,2) or channel is None or channel<=0 or x["pay_method"]!=method or x["pay_channel"]!=channel:
        raise ValueError("payment_method")
    if any(v["refund_price"]!=0 for v in (x,y,z)):raise ValueError("payment_refund")
    mode=a["mode"]
    if mode not in ("own","platform"):raise ValueError("payment_mode")
    pay=agree("pay_time",original_if_omitted=mode=="platform")
    change=agree("change_for")
    key="customer_need_paying_money" if mode=="own" else "shop_paid_money"
    collect=agree(key,original_if_omitted=mode=="platform")
    own=mode=="own"
    if method==1:
        if type(pay) is not int or not 1000000000<=pay<=now+30 or x["pay_time"]!=pay or change not in (None,0):
            raise ValueError("payment_online_unconfirmed")
        if collect!=0:
            # 99Food own online payload can repeat the explicitly reported
            # customer total in customer_need_paying_money. Never charge it.
            total=agree("real_pay_price")
            if not own or collect is None or total is None or collect!=total or x[key]!=collect or x["real_pay_price"]!=total:
                raise ValueError("payment_online_collection")
        p={"payment":"PIX" if channel in (212,280) else "ONLINE","payment_online":True,"payment_status":"paid",
           "collect_on_delivery":False,"payment_on_delivery":False,"amount_to_collect":0,
           "provider_platform_payment_on_delivery":False}
    else:
        if channel not in OFFLINE_CHANNELS or collect is None or collect<=0:
            raise ValueError("payment_offline_unconfirmed")
        if pay not in (None,0) and not (type(pay) is int and 1000000000<=pay<=now+30 and x["pay_time"]==pay):
            raise ValueError("payment_offline_time")
        if any(v["change_for"] not in (None,0,change) for v in (x,y,z)) or (change not in (None,0) and (channel!=153 or change<collect)):
            raise ValueError("payment_change")
        p={"payment":"CASH" if channel==153 else "card_on_delivery","payment_online":False,"payment_status":"pending",
           "collect_on_delivery":own,"payment_on_delivery":own,"amount_to_collect":collect/100 if own else 0,
           "provider_platform_payment_on_delivery":not own}
        if own and channel==153 and change:p["change_for"]=change/100
        if not own:p["provider_platform_store_collection"]=collect/100
    p.update(provider_pay_channel=channel,provider_operational_payment_verified=True,provider_payment_review=False)
    return {"store_id":scope.store_id,"request_id":request_id(oid,scope=scope),"event_digest":digest,
      "provider_order_id":oid,"provider_status":a["status"],"observed_epoch":int(now),
      "payment_patch":p,"accounting_authorized":False,"database_write_allowed":False}
