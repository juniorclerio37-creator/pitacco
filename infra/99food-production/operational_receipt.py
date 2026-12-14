"""Build a complete operational receipt without inventing amounts or payment status.

Staging only: the caller must not insert this through the legacy admission RPC.
Operational and accounting contracts remain separately guarded.
"""
import math
from direct_financial_evidence import direct_financial_evidence, cents, stable_value
from verify_event import decode_event
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID
from project_order import field
from customer_contact import real_customer_phone

def money(cents):
    return None if cents is None else cents/100

def safe_text(v,limit=500):
    return v.strip() if isinstance(v,str) and len(v)<=limit else ""

def address_info(response):
    d=response["data"]; i=d.get("order_info",{})
    try:a=field(d,i,"receive_address",False)
    except ValueError:return {}
    if not isinstance(a,dict):return {}
    dest=safe_text(a.get("formatted_address")) or safe_text(a.get("poi_address"))
    if dest.casefold()=="privacy protection":dest=""
    out={"customer":safe_text(a.get("first_name")) or safe_text(a.get("name")),
         "address":dest,"customer_virtual_phone":safe_text(a.get("virtual_phone_number"),80),
         "customer_locator":safe_text(a.get("locator"),80)}
    phone=real_customer_phone(a)
    if phone is not None:out["customer_phone"]=phone
    lat,lng=a.get("poi_lat"),a.get("poi_lng")
    if (a.get("coordinate_type")=="wgs84" and type(lat) in (int,float) and type(lng) in (int,float)
        and math.isfinite(lat) and math.isfinite(lng) and -34<=lat<=6 and -74<=lng<=-28
        and not(float(lat).is_integer() and float(lng).is_integer())):
        out["provider_dispatch"]={"latitude":lat,"longitude":lng}
    return out

def receipt_item(item,original,first,second):
    # Operational identity and nesting have already been compared by the
    # independent projection. Preserve explicit, stable item-level amounts
    # without letting unavailable prices block preparation or inventing zero.
    def price(key):
        return money(stable_value(*(cents(x.get(key)) for x in (original,first,second))))
    return {"name":item["name"],"quantity":item["quantity"],"refunded_quantity":item["refunded_quantity"],
            "unit_price":price("sku_price"),"total":price("total_price"),
            "provider_customer_paid":price("real_price"),
            "modifiers":[receipt_item(*nodes) for nodes in zip(item["modifiers"],
                original.get("sub_item_list",[]),first.get("sub_item_list",[]),second.get("sub_item_list",[]))]}

def raw_items(data):
    return field(data,data.get("order_info",{}),"order_items")

def prepare_operational_receipt(row,first,second,*,now):
    evidence=direct_financial_evidence(row,first,second,now=now)
    candidate=evidence["operational_candidate"]; op=candidate["operational"]; amounts=evidence["amounts_cents"]
    items=[receipt_item(*nodes) for nodes in zip(op["items"],
        raw_items(decode_event(row["payload"])["data"]),raw_items(first["data"]),raw_items(second["data"]))]
    a,b=address_info(first),address_info(second)
    contact={k:v for k,v in b.items() if a.get(k)==v}
    if op["mode"]!="own":
        contact.pop("provider_dispatch",None)
        contact.pop("customer_phone",None)
    r={"source":"99food","environment":"production","is_test":False,"test":False,"provider_sandbox":False,
       "provider_app_id":APP_ID,"provider_shop_id":SHOP_ID,"provider_app_shop_id":APP_SHOP_ID,
       "external_order_id":op["order_id"],"external_order_number":str(op["order_index"]),
       "display_number":str(op["order_index"]),"provider_status":op["status"],
       "logistics":{"own":"loja","platform":"marketplace","pickup":"retirada"}[op["mode"]],
       "items":items,
       "subtotal":money(amounts["order_price"]),"discount":money(amounts["items_discount"]),
       "delivery_fee_customer":money(amounts["delivery_price"]),
       "delivery_fee_discount":money(amounts["delivery_discount"]),
       "provider_service_fee":money(evidence["fees_cents"]["service_price"]),
       "total":money(evidence["customer_total_cents"]),
       "provider_pay_channel":evidence["payment_channel"],
       "payment":None,"payment_status":"unknown","payment_online":None,
       "payment_on_delivery":None,"collect_on_delivery":None,"amount_to_collect":None,
       "provider_payment_review":True,"provider_settlement_unverified":True,
       "provider_finance_state":"unreconciled","provider_operational_verified":True,
       **contact}
    return {"request_id":candidate["request_id"],"event_digest":candidate["event_digest"],
            "event_timestamp":candidate["event_timestamp"],"receipt":r,
            "gross":None,"fees":None,"finance_evidence":evidence,
            "collection_authorized":False,"accounting_authorized":False,"database_write_allowed":False}
