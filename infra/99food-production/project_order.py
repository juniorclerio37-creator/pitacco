"""Read-only production order projection using documented provider values.

No operational admission, accounting, payment confirmation or courier mutation.
Money remains integer BRL cents; missing values are never guessed.
"""
import hashlib
import json
import uuid

from verify_event import exact_id, reject_test_marker
from shop_scope import LEGACY_SCOPE

CANCELLED = frozenset((901,902,903,921,922,923,941,942,943,944,945,946,961,971,981))
MODES = {(2,0):"own",(1,0):"platform",(0,1):"pickup"}
OFFLINE_CHANNELS = {153:"cash",154:"pos",262:"pos_credit",263:"pos_debit",264:"pos_voucher"}


def integer(value, label, minimum=0, maximum=10**12):
    if type(value) is not int or not minimum <= value <= maximum:
        raise ValueError("invalid_"+label)
    return value


def obj(value, label):
    if not isinstance(value, dict):
        raise ValueError("invalid_"+label)
    return value


def field(data, info, key, required=True):
    a,b=data.get(key),info.get(key)
    if a is not None and b is not None and a!=b:
        raise ValueError("conflicting_"+key)
    v=a if a is not None else b
    if required and v is None:
        raise ValueError("missing_"+key)
    return v


def request_id(order_id, *, scope=LEGACY_SCOPE):
    # Same deterministic UUID format as sandbox, with distinct environment.
    payload=json.dumps(["pitacco","99food","production",scope.store_id,
                        scope.app_id,scope.shop_id,scope.app_shop_id,exact_id(order_id)],
                       separators=(",",":")).encode()
    bits=bytearray(hashlib.sha256(payload).digest()[:16])
    bits[6]=(bits[6]&15)|128
    bits[8]=(bits[8]&63)|128
    return str(uuid.UUID(bytes=bytes(bits)))


def item(value, depth=0):
    o=obj(value,"item")
    if depth>8:
        raise ValueError("item_depth")
    name=o.get("name")
    if not isinstance(name,str) or not name.strip() or len(name)>500:
        raise ValueError("invalid_item_name")
    qty=integer(o.get("amount"),"quantity",1,10000)
    refunded=integer(o.get("submit_refund_amount",0),"refund_quantity",0,qty)
    subs=o.get("sub_item_list",[])
    if not isinstance(subs,list) or len(subs)>500:
        raise ValueError("invalid_modifiers")
    price=integer(o.get("total_price"),"item_total")
    unit=integer(o.get("sku_price"),"item_unit")
    actual=o.get("real_price")
    return {"name":name,"quantity":qty,"refunded_quantity":refunded,
            "unit_cents":unit,"total_cents":price,
            "customer_paid_cents":None if actual is None else integer(actual,"item_paid"),
            "modifiers":[item(x,depth+1) for x in subs]}


def project(response, expected_order_id, *, scope=LEGACY_SCOPE):
    r=obj(response,"response")
    if type(r.get("errno")) is not int or r["errno"]!=0:
        raise ValueError("provider_error")
    d=obj(r.get("data"),"data")
    info=obj(d.get("order_info",{}),"order_info")
    reject_test_marker(d);reject_test_marker(info)
    order=exact_id(field(d,info,"order_id"))
    if order!=exact_id(expected_order_id):
        raise ValueError("order_scope")
    shop=obj(field(d,info,"shop"),"shop")
    if exact_id(shop.get("shop_id"))!=scope.shop_id or shop.get("app_shop_id")!=scope.app_shop_id:
        raise ValueError("shop_scope")
    if field(d,info,"country")!="BR":
        raise ValueError("country_scope")
    status=integer(field(d,info,"status"),"status")
    if status not in (100,200,400,500,600) and status not in CANCELLED:
        raise ValueError("unknown_status")
    mode=MODES.get((integer(field(d,info,"delivery_type"),"delivery_type"),
                    integer(field(d,info,"fulfillment_mode"),"fulfillment_mode")))
    if mode is None:
        raise ValueError("unknown_mode")
    method=integer(field(d,info,"pay_method"),"pay_method",1,2)
    channel=integer(field(d,info,"pay_channel"),"pay_channel",1)
    price=obj(field(d,info,"price"),"price")
    fees=obj(price.get("others_fees",{}),"fees")
    amounts={}
    for k in ("order_price","items_discount","delivery_discount","delivery_price",
              "store_charged_delivery_price","real_price","real_pay_price",
              "refund_price","shop_paid_money","customer_need_paying_money",
              "service_price","meal_top_up_price","in_sale_refund_to_c_fee"):
        amounts[k]=None if price.get(k) is None else integer(price[k],k)
    extra={k:None if fees.get(k) is None else integer(fees[k],k)
           for k in ("small_order_price","total_tip_money","service_price",
                     "coupon_discount","meal_top_up_price")}
    if amounts["order_price"] is None:
        raise ValueError("missing_order_price")
    blockers=[]
    # Platform courier pays the STORE. Own courier collects from CUSTOMER.
    # Never use customer total or order gross as a substitute.
    collect=None
    recipient=None
    if mode=="own":
        collect=amounts["customer_need_paying_money"]
        recipient="customer"
    elif mode=="platform":
        collect=amounts["shop_paid_money"]
        recipient="platform_courier"
    else:
        blockers.append("pickup_payment_contract_review")
    if collect is None:
        blockers.append("collection_amount_missing")
    if method==1 and collect not in (None,0):
        blockers.append("online_with_collection_review")
    if method==2 and channel not in OFFLINE_CHANNELS:
        blockers.append("offline_channel_review")
    change=field(d,info,"change_for",False)
    if change is not None:
        change=integer(change,"change_for")
        if change and (channel!=153 or (collect is not None and change<collect)):
            blockers.append("change_review")
    items=field(d,info,"order_items")
    if not isinstance(items,list) or not 1<=len(items)<=500:
        raise ValueError("invalid_items")
    mapped=[item(x) for x in items]
    if sum(x["total_cents"] for x in mapped)!=amounts["order_price"]:
        blockers.append("item_total_mismatch")
    promos=field(d,info,"promotions",False)
    if promos is None:
        blockers.append("promotion_data_missing")
    elif not isinstance(promos,list):
        raise ValueError("invalid_promotions")
    else:
        for p in promos:
            p=obj(p,"promotion")
            for k in ("promo_type","promo_discount","shop_subside_price"):
                integer(p.get(k),k)
    return {"environment":"production","order_id":order,
            "order_index":integer(field(d,info,"order_index"),"order_index",1),
            "request_id":request_id(order,scope=scope),"provider_status":status,
            "terminal":status==600 or status in CANCELLED,"mode":mode,
            "logistics":"loja" if mode=="own" else "marketplace" if mode=="platform" else "retirada",
            "logistics_provider":"99food" if mode=="platform" else None,
            "own_courier_eligible":mode=="own",
            "partner_dispatch_allowed":False,
            "payment_method":method,"payment_channel":channel,
            "collection_cents":collect,"collection_from":recipient,
            "change_for_cents":change,"price_cents":amounts,"other_fees_cents":extra,
            "items":mapped,"promotions":promos,"review":blockers,
            # Neither real_price nor gross establishes the final merchant settlement.
            "merchant_settlement_verified":False,"operational_write_allowed":False}
