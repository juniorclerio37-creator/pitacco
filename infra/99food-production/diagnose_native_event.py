"""Read-only report of documented financial fields in authenticated orderNew.

No customer details, items, addresses, credentials, raw events or provider
identifiers are printed. The encrypted inbox was populated only after native
signature verification. This tool never admits or changes an order.
"""
import json
import sqlite3
from pathlib import Path
from event_codec import host_codec
from verify_event import decode_event, exact_id, APP_ID, APP_SHOP_ID, SHOP_ID
from project_order import field

FIELDS=("order_price","items_discount","delivery_discount","delivery_price",
        "store_charged_delivery_price","real_price","real_pay_price",
        "refund_price","shop_paid_money","customer_need_paying_money",
        "service_price","meal_top_up_price","in_sale_refund_to_c_fee")
FEES=("service_price","coupon_discount","meal_top_up_price",
      "small_order_price","total_tip_money")

def financial_event_report(raw, oid):
    e=decode_event(raw)
    if (e.get("type")!="orderNew" or exact_id(e.get("app_id"))!=APP_ID
        or e.get("app_shop_id")!=APP_SHOP_ID
        or exact_id(e["data"]["order_id"])!=exact_id(oid)):
        raise ValueError("event_scope")
    d=e["data"]
    info=d.get("order_info") or {}
    if not isinstance(info,dict):
        raise ValueError("invalid_order_info")
    if "order_id" in info and exact_id(info["order_id"])!=exact_id(oid):
        raise ValueError("order_scope")
    def numbers(obj,fields):
        if obj is None:return None
        if not isinstance(obj,dict):raise ValueError("invalid_amounts")
        return {k:(obj[k] if type(obj.get(k)) is int else None) for k in fields}
    price=field(d,info,"price",False)
    if price is not None and not isinstance(price,dict):
        raise ValueError("invalid_price")
    return {
        "price":numbers(price,FIELDS),
        "others_fees":numbers(price.get("others_fees"),FEES) if price is not None else None,
        "pay_method":numbers({"pay_method":field(d,info,"pay_method",False)},("pay_method",))["pay_method"],
        "pay_channel":numbers({"pay_channel":field(d,info,"pay_channel",False)},("pay_channel",))["pay_channel"],
        "pay_time_present":type(field(d,info,"pay_time",False)) is int,
        "address_present":isinstance(field(d,info,"receive_address",False),dict),
        "items_present":isinstance(field(d,info,"order_items",False),list),
    }

def main():
    path=Path("/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3")
    with sqlite3.connect(path.as_uri()+"?mode=ro",uri=True) as db:
        rows=db.execute("SELECT order_id,body_sha256,payload,state FROM production_inbox WHERE event_type='orderNew' ORDER BY received_at DESC LIMIT 3").fetchall()
    codec=host_codec()
    print("EVENTOS_NEW:",len(rows))
    for i,(oid,digest,payload,state) in enumerate(rows,1):
        try:
            print("EVENTO",i,state,json.dumps(financial_event_report(codec.open(payload,digest),oid)))
        except Exception:
            print("EVENTO",i,"REVIEW_SCHEMA")
if __name__=="__main__":
    main()
