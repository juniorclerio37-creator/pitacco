"""Project independent financial evidence, without gating operational ingestion.

Explicit provider amounts remain cents, unknown fields remain None. No promotion
whitelist, no assumed zero, no customer-to-merchant settlement substitution.
Only identical evidence across the authenticated original and two official
reads is marked stable. Stability is NOT payment/settlement authorization.
"""
from verify_event import decode_event
from operational_admission import verified_operational_candidate

PRICE_FIELDS=("order_price","items_discount","delivery_discount","delivery_price",
 "store_charged_delivery_price","real_price","real_pay_price","refund_price",
 "shop_paid_money","customer_need_paying_money","service_price","meal_top_up_price",
 "in_sale_refund_to_c_fee")
FEE_FIELDS=("small_order_price","total_tip_money","service_price","coupon_discount","meal_top_up_price")

def financial_field(data, key):
    info=data.get("order_info")
    info=info if isinstance(info,dict) else {}
    a,b=data.get(key),info.get(key)
    if a is not None and b is not None and a!=b:return None
    return a if a is not None else b

def cents(x):
    return x if type(x) is int and 0<=x<=10**12 else None

def finance_snapshot(data):
    price=financial_field(data,"price")
    price=price if isinstance(price,dict) else {}
    fees=price.get("others_fees")
    fees=fees if isinstance(fees,dict) else {}
    return {"amounts":{k:cents(price.get(k)) for k in PRICE_FIELDS},
            "fees":{k:cents(fees.get(k)) for k in FEE_FIELDS},
            "payment_method":cents(financial_field(data,"pay_method")),
            "payment_channel":cents(financial_field(data,"pay_channel")),
            "payment_time":cents(financial_field(data,"pay_time")),
            "change_for":cents(financial_field(data,"change_for"))}

def stable_value(*values):
    # None never stands for zero; no missing original evidence is fabricated.
    return values[0] if values[0] is not None and all(v==values[0] for v in values) else None

def direct_financial_evidence(row,first,second,*,now):
    candidate=verified_operational_candidate(row,first,second,now=now)
    samples=[finance_snapshot(data) for data in (decode_event(row["payload"])["data"],first["data"],second["data"])]
    amounts={k:stable_value(*(s["amounts"][k] for s in samples)) for k in PRICE_FIELDS}
    fees={k:stable_value(*(s["fees"][k] for s in samples)) for k in FEE_FIELDS}
    return {"operational_candidate":candidate,"amounts_cents":amounts,"fees_cents":fees,
            "payment_method":stable_value(*(s["payment_method"] for s in samples)),
            "payment_channel":stable_value(*(s["payment_channel"] for s in samples)),
            "payment_time":stable_value(*(s["payment_time"] for s in samples)),
            "change_for_cents":stable_value(*(s["change_for"] for s in samples)),
            "customer_total_cents":amounts["real_pay_price"],
            "provider_gross_cents":amounts["real_price"],
            "merchant_settlement_cents":None,
            "own_customer_collection_cents":amounts["customer_need_paying_money"] if candidate["operational"]["mode"]=="own" else None,
            "platform_store_collection_cents":amounts["shop_paid_money"] if candidate["operational"]["mode"]=="platform" else None,
            "collection_authorized":False,"accounting_authorized":False}
