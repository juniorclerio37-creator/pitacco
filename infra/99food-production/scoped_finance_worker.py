"""Scoped, read-only provider evidence worker for the operational ledger.

No provider POSTs. The SQL claim sets a retry deadline; uncertain reads or
conflicting evidence never become financial updates. Never log payloads.
This is a candidate; compare the deployed primary projection before cutover.
"""
import re
import time
from project_order import field, integer, obj, project, request_id, MODES, OFFLINE_CHANNELS
from verify_event import exact_id, reject_test_marker
from shop_scope import ShopScope
from scoped_payment_evidence import operational_payment

def bound_claim(admission,scope):
    if not isinstance(scope,ShopScope) or scope.connection_id is None:
        raise ValueError("finance_connection_required")
    if not isinstance(admission,dict) or admission.get("connection_id")!=scope.connection_id or admission.get("store_id")!=scope.store_id:
        raise ValueError("finance_claim_scope")
    oid=exact_id(admission.get("provider_order_id"))
    if admission.get("request_id")!=request_id(oid,scope=scope):
        raise ValueError("finance_claim_request")
    digest=admission.get("event_digest")
    if not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest):
        raise ValueError("finance_claim_digest")
    return oid

def payment_projection(response,oid,scope):
    # Payment evidence is independent of reconciliation of product totals.
    # A sparse order price is not grounds to guess the collection amount.
    r=obj(response,"response")
    if type(r.get("errno")) is not int or r["errno"]!=0:
        raise ValueError("provider_error")
    d=obj(r.get("data"),"data"); info=obj(d.get("order_info",{}),"order_info")
    reject_test_marker(d);reject_test_marker(info)
    if exact_id(field(d,info,"order_id"))!=oid or field(d,info,"country")!="BR":
        raise ValueError("finance_order_scope")
    shop=obj(field(d,info,"shop"),"shop")
    if exact_id(shop.get("shop_id"))!=scope.shop_id or shop.get("app_shop_id")!=scope.app_shop_id:
        raise ValueError("finance_shop_scope")
    status=integer(field(d,info,"status"),"status")
    mode=MODES.get((integer(field(d,info,"delivery_type"),"delivery_type"),integer(field(d,info,"fulfillment_mode"),"fulfillment_mode")))
    if mode not in ("own","platform") or status not in (100,200,400,500,600) or (mode=="own" and status==600):
        raise ValueError("finance_payment_state")
    method=integer(field(d,info,"pay_method"),"pay_method",1,2)
    channel=integer(field(d,info,"pay_channel"),"pay_channel",1,10**12)
    price=obj(field(d,info,"price"),"price")
    collect=integer(price.get("customer_need_paying_money" if mode=="own" else "shop_paid_money"),"collection")
    change=field(d,info,"change_for",False)
    if change is not None:change=integer(change,"change_for")
    patch=dict(provider_operational_payment_verified=True,provider_payment_review=False,provider_pay_channel=channel)
    if method==1:
        if collect!=0 or change not in (None,0) or integer(field(d,info,"pay_time"),"pay_time",1)<=0:
            raise ValueError("finance_online_evidence")
        patch.update(payment="PIX" if channel in (212,280) else "ONLINE",payment_status="paid",
                     payment_online=True,collect_on_delivery=False,payment_on_delivery=False,
                     provider_platform_payment_on_delivery=False,amount_to_collect=0)
    else:
        if channel not in OFFLINE_CHANNELS or collect<=0 or field(d,info,"pay_time",False) not in (None,0):
            raise ValueError("finance_offline_evidence")
        own=mode=="own"
        patch.update(payment="CASH" if channel==153 else "card_on_delivery",payment_status="pending",
                     payment_online=False,collect_on_delivery=own,payment_on_delivery=own,
                     provider_platform_payment_on_delivery=not own,amount_to_collect=collect/100 if own else 0)
        if not own:patch["provider_platform_store_collection"]=collect/100
        if change:
            if not own or channel!=153 or change<collect:raise ValueError("finance_change")
            patch["change_for"]=change/100
    return dict(provider_status=status,accounting_authorized=False,database_write_allowed=False,payment_patch=patch)

def final_projection(response,oid,scope):
    p=project(response,oid,scope=scope)
    a=p["price_cents"]; f=p["other_fees_cents"]; promos=p["promotions"]
    if p["provider_status"]!=600 or p["mode"] not in ("own","platform"):
        raise ValueError("finance_not_completed")
    if set(p["review"])-{"collection_amount_missing"} or promos is None:
        raise ValueError("finance_projection_review")
    if a["refund_price"]!=0 or a["in_sale_refund_to_c_fee"] not in (None,0):
        raise ValueError("finance_refund_review")
    def refunded(items):
        return any(x["refunded_quantity"] or refunded(x["modifiers"]) for x in items)
    if refunded(p["items"]):raise ValueError("finance_refund_review")
    if any(f[k] not in (None,0) for k in ("small_order_price","meal_top_up_price","total_tip_money")) or a["meal_top_up_price"] not in (None,0):
        raise ValueError("finance_additional_fee_review")
    sub=integer(a["order_price"],"subtotal",1)
    disc=integer(a["items_discount"],"discount",0,sub)
    dd=integer(a["delivery_discount"],"delivery_discount")
    if any(x["promo_type"] not in (2,3,11) or x["shop_subside_price"]>x["promo_discount"] for x in promos):
        raise ValueError("finance_promotion_review")
    # Never subtract a coupon twice: the official item discount must already
    # reconcile to the item and coupon promotion components.
    if sum(x["promo_discount"] for x in promos if x["promo_type"] in (2,11))!=disc or sum(x["promo_discount"] for x in promos if x["promo_type"]==3)!=dd:
        raise ValueError("finance_promotion_mismatch")
    coupon=f["coupon_discount"]
    if coupon is not None and coupon!=sum(x["promo_discount"] for x in promos if x["promo_type"]==11):
        raise ValueError("finance_coupon_mismatch")
    freight=a["delivery_price"]; service=f["service_price"]; sf=a["store_charged_delivery_price"]; total=a["real_pay_price"]
    if p["mode"]=="own":
        if None in (total,freight,service) or total!=sub-disc+freight+service:
            raise ValueError("finance_own_total")
        base=sub-disc;gross=total
    else:
        if sf is None:raise ValueError("finance_store_freight")
        base=max(0,sub-disc-dd-sf);gross=base
    return dict(provider_status=600,database_write_allowed=False,merchant_settlement_cents=None,
                mode=p["logistics"],subtotal_cents=sub,discount_cents=disc,delivery_discount_cents=dd,
                freight_cents=freight,service_cents=service,store_freight_cents=sf,
                customer_total_cents=total,base_cents=base,gross_cents=gross)

def cycle(db,reader,lane,*,scope,load_original=None,now=time.time):
    if lane not in ("payment","reconciliation") or db.scope!=scope or reader.scope!=scope:
        raise ValueError("finance_lane_scope")
    claim=db.claim_finance(lane)
    if not isinstance(claim,dict):raise ValueError("finance_claim")
    if claim.get("status") in ("empty","disabled"):return {"status":claim["status"]}
    if claim.get("status")!="claimed":raise ValueError("finance_claim_state")
    a=claim.get("admission"); oid=bound_claim(a,scope)
    if lane=="payment":
        # Never accept a missing, substituted or conflicting original event.
        if load_original is None:raise ValueError("finance_original_loader_required")
        original=load_original(oid,a["event_digest"])
        if original is None:return {"status":"review"}
        first=reader.detail(oid);second=reader.detail(oid)
        proof=operational_payment(a,original,first,second,now=int(now()),scope=scope)
    else:
        first=final_projection(reader.detail(oid),oid,scope)
        second=final_projection(reader.detail(oid),oid,scope)
        if first!=second:return {"status":"review"}
        proof=dict(store_id=scope.store_id,provider_order_id=oid,request_id=a["request_id"],
                   event_digest=a["event_digest"],observed_epoch=int(now()),**second)
    result=db.submit_finance(lane,proof)
    if not isinstance(result,dict) or result.get("status") not in ("verified","duplicate"):
        raise ValueError("finance_submit_unconfirmed")
    return {"status":"reconciled"}
