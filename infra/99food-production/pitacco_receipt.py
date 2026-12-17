"""Adapt a verified provider detail to the Pitacco receipt contract.

This first pilot candidate is intentionally narrower than the read-only
projection: own delivery, no promotions, known payment and exact amounts.
Other cases stay in review, never become incomplete financial records.
No database write, provider mutation or automatic acceptance here.
"""
import math
from verify_event import decode_event, exact_id
from project_order import project, field, obj, integer
from shop_scope import LEGACY_SCOPE

def brl(cents):
    return integer(cents,"cents") / 100

def text(value,limit=500):
    if value is None: return ""
    if not isinstance(value,str) or len(value)>limit:
        raise ValueError("invalid_text")
    return value.strip()

def receipt_item(x):
    if x["refunded_quantity"]:
        raise ValueError("refunded_item_review")
    return {"name":x["name"],"quantity":x["quantity"],
            "unit_price":brl(x["unit_cents"]),"total":brl(x["total_cents"]),
            "modifiers":[receipt_item(y) for y in x["modifiers"]]}

def prepare_receipt(response,order_id,*,scope=LEGACY_SCOPE):
    p=project(response,order_id,scope=scope)
    d=response["data"]; info=d.get("order_info",{})
    blockers=list(p["review"])
    if p["provider_status"] not in (100,200):
        blockers.append("not_new_or_accepted")
    if p["mode"]!="own":
        blockers.append("pilot_own_delivery_only")
    a=p["price_cents"]; f=p["other_fees_cents"]
    # Customer discounts and merchant subsidies are different amounts.
    # Do not use a guessed discount or net settlement in the operational record.
    if p["promotions"]!=[] or a["items_discount"]!=0 or a["delivery_discount"]!=0 or f["coupon_discount"]!=0:
        blockers.append("promotion_contract_review")
    if any(f[k] not in (0,None) for k in ("small_order_price","meal_top_up_price","total_tip_money")) or a["meal_top_up_price"] not in (0,None):
        blockers.append("additional_fee_review")
    if a["refund_price"]!=0 or a["in_sale_refund_to_c_fee"] not in (0,None):
        blockers.append("refund_review")
    subtotal=a["order_price"]
    delivery=a["delivery_price"]
    service=f["service_price"]
    total=a["real_pay_price"]
    if None in (subtotal,delivery,service,total) or subtotal<=0:
        blockers.append("incomplete_amount")
    elif subtotal+delivery+service!=total:
        blockers.append("customer_total_mismatch")
    elif a["real_price"]!=subtotal+delivery:
        blockers.append("merchant_gross_review")
    paid=p["payment_method"]==1
    cash=p["payment_method"]==2 and p["payment_channel"]==153
    pos=p["payment_method"]==2 and p["payment_channel"] in (154,262,263,264)
    if not (paid or cash or pos):
        blockers.append("payment_channel_review")
    if paid:
        pay_time=field(d,info,"pay_time",False)
        if type(pay_time) is not int or pay_time<=0 or p["collection_cents"]!=0:
            blockers.append("online_payment_evidence_missing")
    elif p["collection_cents"]!=total or total in (None,0):
        blockers.append("collection_reconciliation")
    address=field(d,info,"receive_address",False)
    if not isinstance(address,dict):
        blockers.append("delivery_address_missing")
        address={}
    lat=address.get("poi_lat"); lng=address.get("poi_lng")
    valid_point=(type(lat) in (int,float) and type(lng) in (int,float)
                 and math.isfinite(lat) and math.isfinite(lng)
                 and -34<=lat<=6 and -74<=lng<=-28
                 and not (float(lat).is_integer() and float(lng).is_integer())
                 and address.get("coordinate_type")=="wgs84")
    if not valid_point:
        blockers.append("provider_point_unavailable")
    full_address=text(address.get("formatted_address") or address.get("poi_address"))
    if not full_address or full_address.casefold()=="privacy protection":
        blockers.append("delivery_address_missing")
    if any(x["refunded_quantity"] for x in p["items"]):
        blockers.append("refunded_item_review")
    result={"request_id":p["request_id"],"order_id":p["order_id"],
            "review":sorted(set(blockers)),"receipt":None,
            "operational_write_allowed":False}
    if blockers: return result
    method=("CASH" if cash else "card_on_delivery" if pos else
            "PIX" if p["payment_channel"] in (212,280) else "ONLINE")
    customer=text(address.get("first_name")) or text(address.get("name"))
    phone=text(address.get("virtual_phone_number"),80)
    locator=text(address.get("locator"),80)
    receipt={"source":"99food","environment":"production","is_test":False,
             "test":False,"provider_sandbox":False,
             "provider_app_id":scope.app_id,"provider_shop_id":scope.shop_id,
             "provider_app_shop_id":scope.app_shop_id,
             "external_order_id":p["order_id"],
             "external_order_number":str(p["order_index"]),
             "display_number":str(p["order_index"]),
             "provider_status":p["provider_status"],"logistics":"loja",
             "customer":customer,"address":full_address,
             "provider_dispatch":{"latitude":lat,"longitude":lng},
             "customer_virtual_phone":phone,"customer_locator":locator,
             "items":[receipt_item(x) for x in p["items"]],
             "subtotal":brl(subtotal),"discount":0,
             "delivery_fee_customer":brl(delivery),"provider_service_fee":brl(service),
             "total":brl(total),"payment":method,"payment_status":"paid" if paid else "pending",
             "payment_on_delivery":not paid,"collect_on_delivery":not paid,
             "amount_to_collect":brl(p["collection_cents"]),
             "provider_pay_channel":p["payment_channel"],
             "provider_payment_review":False,"provider_settlement_unverified":True}
    if cash and p["change_for_cents"]:
        receipt["change_for"]=brl(p["change_for_cents"])
    result["receipt"]=receipt
    return result

def offline_payment_timestamp_ok(pay,event_pay,ts):
    if all(v is None or (type(v) is int and v==0) for v in (pay,event_pay)):
        return True
    return (
        type(pay) is int and type(event_pay) is int
        and type(ts) is int
        and 1000000000 <= pay == event_pay <= ts+30
    )


def prepare_verified_own(response,order_id,raw,*,scope):
    """Verified own-fleet order with item/freight promotions.
    Require matching original financial evidence and exact customer collection.
    """
    if scope.connection_id is None:raise ValueError("secondary_scope_required")
    p=project(response,order_id,scope=scope)
    e=decode_event(raw)
    if e.get("type")!="orderNew" or exact_id(e.get("app_id"))!=scope.app_id or e.get("app_shop_id")!=scope.app_shop_id or exact_id(e["data"]["order_id"])!=p["order_id"]:
        raise ValueError("event_scope")
    ep=project({"errno":0,"data":e["data"]},order_id,scope=scope)
    paid=p["payment_method"]==1
    blockers=[x for x in p["review"]+ep["review"] if not (paid and x=="online_with_collection_review")]
    a,ea=p["price_cents"],ep["price_cents"]
    f,ef=p["other_fees_cents"],ep["other_fees_cents"]
    d=response["data"];info=d.get("order_info",{})
    original=e["data"];oi=original.get("order_info",{})
    pay=field(d,info,"pay_time",False)
    event_pay=field(original,oi,"pay_time",False)
    if p["mode"]!=ep["mode"] or p["mode"]!="own" or p["provider_status"] not in (100,200) or ep["provider_status"]!=100 or p["order_index"]!=ep["order_index"]:
        blockers.append("paid_own_state_review")
    channel=p["payment_channel"]
    if p["payment_method"]!=ep["payment_method"] or channel!=ep["payment_channel"]:
        blockers.append("payment_changed")
    if paid:
        if type(pay) is not int or pay<=0 or pay!=event_pay:
            blockers.append("online_payment_evidence_missing")
    elif channel not in (153,154,262,263,264):
        blockers.append("offline_channel_review")
    elif not offline_payment_timestamp_ok(pay,event_pay,e.get("timestamp")):
        blockers.append("offline_payment_evidence_conflict")
    keys=("order_price","items_discount","delivery_discount","delivery_price","store_charged_delivery_price","real_price","real_pay_price","refund_price","customer_need_paying_money")
    if any(a[k]!=ea[k] for k in keys) or any(f[k]!=ef[k] for k in ("service_price","coupon_discount","small_order_price","total_tip_money")) or p["items"]!=ep["items"] or p["promotions"]!=ep["promotions"]:
        blockers.append("original_financial_conflict")
    subtotal,discount,freight_discount,freight,service,total=(a["order_price"],a["items_discount"],a["delivery_discount"],a["delivery_price"],f["service_price"],a["real_pay_price"])
    promos=p["promotions"] or []
    extra=sum(x["promo_discount"] for x in promos
              if x["promo_type"]==11)
    if None in (subtotal,discount,freight_discount,freight,service,total) or not 0<=discount<subtotal or total<=0 or subtotal-discount+freight+service!=total or (a["real_price"]!=total+extra if extra
        else a["real_price"] not in
        (total,subtotal-discount+freight)) or (paid and p["collection_cents"] not in (0,total)) or (not paid and p["collection_cents"]!=total):
        blockers.append("paid_total_reconciliation")
    promos=p["promotions"] or []
    if any(x["promo_type"] not in (2,3,11)
        or (x["promo_type"]==11 and
            (not paid or x["shop_subside_price"]!=0))
        or x["shop_subside_price"]>x["promo_discount"] for x in promos) or sum(x["promo_discount"] for x in promos if x["promo_type"] in (2,11))!=discount or sum(x["promo_discount"] for x in promos if x["promo_type"]==3)!=freight_discount or f["coupon_discount"]!=discount+freight_discount-extra:
        blockers.append("promotion_reconciliation")
    if any(x["refunded_quantity"] for x in p["items"]) or a["refund_price"]!=0 or a["in_sale_refund_to_c_fee"] not in (0,None) or any(f[k] not in (0,None) for k in ("small_order_price","meal_top_up_price","total_tip_money")) or a["meal_top_up_price"] not in (0,None) or (paid and p["change_for_cents"] not in (None,0)) or p["change_for_cents"]!=ep["change_for_cents"]:
        blockers.append("additional_fee_or_refund_review")
    address=field(d,info,"receive_address",False) or {}
    if not isinstance(address,dict):raise ValueError("invalid_address")
    lat,lng=address.get("poi_lat"),address.get("poi_lng")
    dest=text(address.get("formatted_address") or address.get("poi_address"))
    if not dest or dest.casefold()=="privacy protection" or not(type(lat) in (int,float) and type(lng) in (int,float) and math.isfinite(lat) and math.isfinite(lng) and -34<=lat<=6 and -74<=lng<=-28 and not(float(lat).is_integer() and float(lng).is_integer()) and address.get("coordinate_type")=="wgs84"):
        blockers.append("provider_point_or_address_missing")
    result={"request_id":p["request_id"],"order_id":p["order_id"],"review":sorted(set(blockers)),"receipt":None,"operational_write_allowed":False}
    if blockers:return result
    result["receipt"]={"source":"99food","environment":"production","is_test":False,"test":False,"provider_sandbox":False,
        "provider_app_id":scope.app_id,"provider_shop_id":scope.shop_id,"provider_app_shop_id":scope.app_shop_id,"external_order_id":p["order_id"],
        "external_order_number":str(p["order_index"]),"display_number":str(p["order_index"]),"provider_status":p["provider_status"],
        "logistics":"loja","customer":text(address.get("first_name")) or text(address.get("name")),"address":dest,
        "provider_dispatch":{"latitude":lat,"longitude":lng},"customer_virtual_phone":text(address.get("virtual_phone_number"),80),
        "customer_locator":text(address.get("locator"),80),"items":[receipt_item(x) for x in p["items"]],
        "subtotal":brl(subtotal),"discount":brl(discount),"delivery_fee_customer":brl(freight),"delivery_fee_discount":brl(freight_discount),
        "provider_service_fee":brl(service),"provider_store_charged_delivery":None if a["store_charged_delivery_price"] is None else brl(a["store_charged_delivery_price"]),
        "provider_item_shop_subsidy":brl(sum(x["shop_subside_price"] for x in promos if x["promo_type"]==2)),
        "provider_freight_shop_subsidy":brl(sum(x["shop_subside_price"] for x in promos if x["promo_type"]==3)),
        "total":brl(total),"payment":("PIX" if channel in (212,280) else "ONLINE") if paid else ("CASH" if channel==153 else "card_on_delivery"),"payment_status":"paid" if paid else "pending",
        "payment_online":paid,"payment_on_delivery":not paid,"collect_on_delivery":not paid,"amount_to_collect":0 if paid else brl(total),
        "provider_pay_channel":p["payment_channel"],"provider_payment_review":False,"provider_settlement_unverified":True,
        "provider_verified_own":True,"provider_paid_own_verified":paid,"provider_original_payment_time":pay if paid else 0,
        "provider_reported_pay_time":pay}
    if not paid and channel==153 and p["change_for_cents"]:
        result["receipt"]["change_for"]=brl(p["change_for_cents"])
    return result
