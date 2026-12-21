"""Adapt a verified provider detail to the Pitacco receipt contract.

This first pilot candidate is intentionally narrower than the read-only
projection: own delivery, no promotions, known payment and exact amounts.
Other cases stay in review, never become incomplete financial records.
No database write, provider mutation or automatic acceptance here.
"""
import math
from project_order import project, field, obj, integer
from verify_event import APP_SHOP_ID, APP_ID, SHOP_ID

def brl(cents):
    return integer(cents,"cents") / 100

def text(value,limit=500):
    if value is None: return ""
    if not isinstance(value,str) or len(value)>limit:
        raise ValueError("invalid_text")
    return value.strip()

def delivery_address_notes(address):
    """Only copy explicit address instructions; optional values never block intake.

    Different provider payload versions may send a complement or reference
    under a dedicated field. Never include contact, PIN or raw payload data.
    """
    result=[]
    seen=set()
    for label, keys in (
        ("Complemento", ("complement", "address_complement", "address_detail", "detail_address", "house_number")),
        ("Ponto de referência", ("reference", "reference_point", "address_reference", "landmark")),
        ("Orientações de entrega", ("delivery_instructions", "delivery_note", "address_remark", "remark")),
    ):
        for key in keys:
            value=address.get(key)
            if not isinstance(value,str): continue
            value=value.strip()
            if not value or value.casefold()=="privacy protection" or value in seen: continue
            seen.add(value)
            result.append(label+": "+value[:4000])
    return "\n".join(result)

def receipt_item(x):
    if x["refunded_quantity"]:
        raise ValueError("refunded_item_review")
    return {"name":x["name"],"quantity":x["quantity"],
            "unit_price":brl(x["unit_cents"]),"total":brl(x["total_cents"]),
            "modifiers":[receipt_item(y) for y in x["modifiers"]]}

def prepare_receipt(response,order_id):
    p=project(response,order_id)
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
             "provider_app_id":APP_ID,"provider_shop_id":SHOP_ID,
             "provider_app_shop_id":APP_SHOP_ID,
             "external_order_id":p["order_id"],
             "external_order_number":str(p["order_index"]),
             "display_number":str(p["order_index"]),
             "provider_status":p["provider_status"],"logistics":"loja",
             "customer":customer,"address":full_address,"notes":delivery_address_notes(address),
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
