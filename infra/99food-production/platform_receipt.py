"""Native 99Food online orders: operational receipt with separate product value.

The authenticated orderNew event can supply payment evidence missing from a
fresh detail. It cannot override a contradictory fresh value, status or scope.
The customer total remains unknown when neither source supplies it.
"""
from project_order import project, field
from verify_event import exact_id, decode_event
from shop_scope import LEGACY_SCOPE
from pitacco_receipt import brl, text, receipt_item
from platform_financial import native_financial_preview

def prepare_platform_receipt(response, order_id, raw, *, scope=LEGACY_SCOPE):
    p=project(response,order_id,scope=scope)
    if p["mode"]!="platform":
        raise ValueError("native_platform_required")
    e=decode_event(raw)
    if (e.get("type")!="orderNew" or exact_id(e.get("app_id"))!=scope.app_id
        or e.get("app_shop_id")!=scope.app_shop_id
        or exact_id(e["data"]["order_id"])!=p["order_id"]):
        raise ValueError("event_scope")
    ep=project({"errno":0,"data":e["data"]},order_id,scope=scope)
    if ep["mode"]!="platform" or ep["provider_status"]!=100:
        raise ValueError("event_state")
    if ep["payment_method"]!=p["payment_method"] or ep["payment_channel"]!=p["payment_channel"]:
        raise ValueError("payment_changed")
    a=p["price_cents"]; ea=ep["price_cents"]
    if any(a[k]!=ea[k] for k in ("order_price","items_discount","delivery_discount","refund_price")):
        raise ValueError("amount_changed")
    if p["items"]!=ep["items"] or p["promotions"]!=ep["promotions"]:
        raise ValueError("items_or_promotions_changed")
    v=native_financial_preview(response,order_id,scope=scope)
    blockers=[x for x in v["review"] if x not in ("customer_total_not_provided","provider_gross_not_provided")]
    blockers.extend(x for x in ep["review"] if x!="collection_amount_missing")
    if p["provider_status"]!=100:
        blockers.append("not_new")
    if p["payment_method"]!=1 or ep["collection_cents"]!=0 or p["collection_cents"] not in (None,0):
        blockers.append("platform_online_payment_required")
    event_pay=field(e["data"],e["data"].get("order_info",{}),"pay_time",False)
    d=response["data"]; info=d.get("order_info",{})
    pay=field(d,info,"pay_time",False)
    if type(event_pay) is not int or event_pay<=0 or pay not in (None,event_pay):
        blockers.append("online_payment_evidence_missing")
    if a["refund_price"]!=0 or a["in_sale_refund_to_c_fee"] not in (None,0):
        blockers.append("refund_review")
    if v["product_net_cents"] is None or v["product_net_cents"]<=0:
        blockers.append("product_value_review")
    if any(x["refunded_quantity"] for x in p["items"]):
        blockers.append("refund_review")
    result={"request_id":p["request_id"],"order_id":p["order_id"],
            "review":sorted(set(blockers)),"receipt":None,"operational_write_allowed":False}
    if blockers:return result
    def known(k):
        x,y=a[k],ea[k]
        if x is not None and y is not None and x!=y:raise ValueError("financial_conflict")
        return x if x is not None else y
    def money(x):
        return None if x is None else brl(x)
    address=field(d,info,"receive_address",False) or {}
    if not isinstance(address,dict):raise ValueError("invalid_address")
    # The platform owns delivery; coordinates and address are not required
    # for the merchant to prepare an order, nor are they invented.
    customer=text(address.get("first_name")) or text(address.get("name"))
    r={"source":"99food","environment":"production","is_test":False,"test":False,
       "provider_sandbox":False,"provider_app_id":scope.app_id,"provider_shop_id":scope.shop_id,
       "provider_app_shop_id":scope.app_shop_id,"external_order_id":p["order_id"],
       "external_order_number":str(p["order_index"]),"display_number":str(p["order_index"]),
       "provider_status":100,"logistics":"marketplace","customer":customer,
       "address":text(address.get("formatted_address") or address.get("poi_address")),
       "items":[receipt_item(x) for x in p["items"]],
       "subtotal":brl(a["order_price"]),"discount":brl(a["items_discount"]),
       "provider_product_net":brl(v["product_net_cents"]),
       "provider_gross_basis":"product_net_after_customer_discount",
       "provider_merchant_rule_basis":money(v["merchant_rule_basis_cents"]),
       "provider_merchant_rule_basis_kind":v["merchant_rule_basis_kind"],
       "provider_customer_total":money(known("real_pay_price")),
       "total":money(known("real_pay_price")),
       "provider_gross":money(known("real_price")),
       "provider_customer_total_unknown":known("real_pay_price") is None,
       "delivery_fee_customer":money(known("delivery_price")),
       "delivery_fee_discount":money(a["delivery_discount"]),
       "provider_store_charged_delivery":money(known("store_charged_delivery_price")),
       "provider_service_fee":money(v["service_fee_cents"]),
       "provider_item_shop_subsidy":money(v["item_shop_subsidy_cents"]),
       "provider_freight_shop_subsidy":money(v["freight_shop_subsidy_cents"]),
       "payment":"PIX" if p["payment_channel"] in (212,280) else "ONLINE",
       "payment_status":"paid","payment_online":True,"payment_on_delivery":False,
       "collect_on_delivery":False,"amount_to_collect":0,
       "provider_pay_channel":p["payment_channel"],"provider_payment_review":False,
       "provider_settlement_unverified":True}
    result["receipt"]=r
    return result

def prepare_verified_platform(response, order_id, raw, *, scope):
    if scope.connection_id is None:raise ValueError("secondary_scope_required")
    p=project(response,order_id,scope=scope)
    if p["mode"]!="platform":
        raise ValueError("native_platform_required")
    e=decode_event(raw)
    if (e.get("type")!="orderNew" or exact_id(e.get("app_id"))!=scope.app_id
        or e.get("app_shop_id")!=scope.app_shop_id
        or exact_id(e["data"]["order_id"])!=p["order_id"]):
        raise ValueError("event_scope")
    ep=project({"errno":0,"data":e["data"]},order_id,scope=scope)
    if ep["mode"]!="platform" or ep["provider_status"]!=100:
        raise ValueError("event_state")
    if ep["payment_method"]!=p["payment_method"] or ep["payment_channel"]!=p["payment_channel"]:
        raise ValueError("payment_changed")
    a=p["price_cents"]; ea=ep["price_cents"]
    if any(a[k]!=ea[k] for k in ("order_price","items_discount","delivery_discount","refund_price")):
        raise ValueError("amount_changed")
    if p["items"]!=ep["items"] or p["promotions"]!=ep["promotions"]:
        raise ValueError("items_or_promotions_changed")
    v=native_financial_preview(response,order_id,scope=scope)
    paid=p["payment_method"]==1
    channel=p["payment_channel"]
    allowed_missing=("customer_total_not_provided","provider_gross_not_provided")
    if not paid and ep["collection_cents"] is not None:
        allowed_missing+=("platform_payment_amount_not_provided",)
    blockers=[x for x in v["review"] if x not in allowed_missing]
    blockers.extend(x for x in ep["review"] if x!="collection_amount_missing")
    if p["provider_status"] not in (100,200) or p["order_index"]!=ep["order_index"]:
        blockers.append("not_new")
    if paid and (ep["collection_cents"]!=0 or p["collection_cents"] not in (None,0)):
        blockers.append("platform_online_payment_required")
    if not paid and (channel not in (153,154,262,263,264) or ep["collection_cents"] is None or p["collection_cents"] not in (None,ep["collection_cents"])):
        blockers.append("platform_collection_review")
    event_pay=field(e["data"],e["data"].get("order_info",{}),"pay_time",False)
    d=response["data"]; info=d.get("order_info",{})
    pay=field(d,info,"pay_time",False)
    if paid and (type(event_pay) is not int or event_pay<=0 or pay not in (None,event_pay)):
        blockers.append("online_payment_evidence_missing")
    from pitacco_receipt import offline_payment_timestamp_ok
    if not paid and not offline_payment_timestamp_ok(pay,event_pay,e.get("timestamp")):
        blockers.append("offline_payment_evidence_conflict")
    if a["refund_price"]!=0 or a["in_sale_refund_to_c_fee"] not in (None,0):
        blockers.append("refund_review")
    if v["product_net_cents"] is None or v["product_net_cents"]<=0:
        blockers.append("product_value_review")
    if any(x["refunded_quantity"] for x in p["items"]):
        blockers.append("refund_review")
    result={"request_id":p["request_id"],"order_id":p["order_id"],
            "review":sorted(set(blockers)),"receipt":None,"operational_write_allowed":False}
    if blockers:return result
    def known(k):
        x,y=a[k],ea[k]
        if x is not None and y is not None and x!=y:raise ValueError("financial_conflict")
        return x if x is not None else y
    def money(x):
        return None if x is None else brl(x)
    address=field(d,info,"receive_address",False) or {}
    if not isinstance(address,dict):raise ValueError("invalid_address")
    # The platform owns delivery; coordinates and address are not required
    # for the merchant to prepare an order, nor are they invented.
    customer=text(address.get("first_name")) or text(address.get("name"))
    r={"source":"99food","environment":"production","is_test":False,"test":False,
       "provider_sandbox":False,"provider_app_id":scope.app_id,"provider_shop_id":scope.shop_id,
       "provider_app_shop_id":scope.app_shop_id,"external_order_id":p["order_id"],
       "external_order_number":str(p["order_index"]),"display_number":str(p["order_index"]),
       "provider_status":p["provider_status"],"logistics":"marketplace","customer":customer,
       "address":text(address.get("formatted_address") or address.get("poi_address")),
       "items":[receipt_item(x) for x in p["items"]],
       "subtotal":brl(a["order_price"]),"discount":brl(a["items_discount"]),
       "provider_product_net":brl(v["product_net_cents"]),
       "provider_gross_basis":"product_net_after_customer_discount",
       "provider_merchant_rule_basis":money(v["merchant_rule_basis_cents"]),
       "provider_merchant_rule_basis_kind":v["merchant_rule_basis_kind"],
       "provider_customer_total":money(known("real_pay_price")),
       "total":money(known("real_pay_price")),
       "provider_gross":money(known("real_price")),
       "provider_customer_total_unknown":known("real_pay_price") is None,
       "delivery_fee_customer":money(known("delivery_price")),
       "delivery_fee_discount":money(a["delivery_discount"]),
       "provider_store_charged_delivery":money(known("store_charged_delivery_price")),
       "provider_service_fee":money(v["service_fee_cents"]),
       "provider_item_shop_subsidy":money(v["item_shop_subsidy_cents"]),
       "provider_freight_shop_subsidy":money(v["freight_shop_subsidy_cents"]),
       "payment":("PIX" if channel in (212,280) else "ONLINE") if paid else ("CASH" if channel==153 else "card_on_delivery"),
       "payment_status":"paid" if paid else "pending","payment_online":paid,"payment_on_delivery":False,
       "collect_on_delivery":False,"amount_to_collect":0,
       "provider_pay_channel":p["payment_channel"],"provider_payment_review":False,
       "provider_settlement_unverified":True,"provider_verified_platform":True,
       "provider_platform_payment_on_delivery":not paid,
       "provider_platform_store_collection":None if paid else money(ep["collection_cents"])}
    result["receipt"]=r
    return result
