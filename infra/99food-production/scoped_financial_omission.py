"""Restore only omitted financial evidence from the authenticated orderNew.

Used as a candidate before the existing strict financial validator, never as
an authorization to write. Current official status, identity, delivery data
and items are not replaced. Explicit changes are not silently reconciled.
"""
import copy
import hashlib
from scoped_payment_evidence import operational_detail
from shop_scope import ShopScope
from project_order import field
from verify_event import decode_event,exact_id,reject_test_marker

def complete_missing_finance(row,detail,*,now,scope):
    if not isinstance(scope,ShopScope) or scope.connection_id is None:raise ValueError("omission_scope")
    if (row.get("app_id"),row.get("app_shop_id"),row.get("shop_id"),row.get("event_type"))!=(*scope.provider_identity,"orderNew"):
        raise ValueError("event_scope")
    raw=row.get("payload")
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=row.get("body_sha256"):
        raise ValueError("event_integrity")
    event=decode_event(raw);reject_test_marker(event)
    ts=event.get("timestamp")
    if type(ts) is not int or ts!=row.get("provider_timestamp") or not now-86400<=ts<=now+30:
        raise ValueError("event_timestamp")
    oid=exact_id(row.get("order_id"))
    if event.get("type")!="orderNew" or exact_id(event.get("app_id"))!=scope.app_id or event.get("app_shop_id")!=scope.app_shop_id or exact_id(event["data"].get("order_id"))!=oid:
        raise ValueError("event_scope")
    original=operational_detail({"errno":0,"data":event["data"]},oid,scope)
    current=operational_detail(detail,oid,scope)
    if original["status"]!=100 or current["status"] not in (100,200):
        raise ValueError("not_open")
    if current["status"]==100 and now-ts>250:raise ValueError("expired_new")
    if any(original[k]!=current[k] for k in ("order_id","order_index","mode","items")):
        raise ValueError("operational_conflict")
    out=copy.deepcopy(detail)
    d=out["data"];i=d.get("order_info",{})
    o=event["data"];oi=o.get("order_info",{})
    # Only enrich a financial container already returned by the official API.
    # Missing entire payment information or promotions use independent intake.
    op=field(o,oi,"price",False);cp=field(d,i,"price",False)
    if not isinstance(op,dict) or not isinstance(cp,dict):return out
    def actual_cents(v):return type(v) is int and 0<=v<=10**12
    # A completed/partial refund is not an admission-time omission.
    if op.get("refund_price")!=0 or cp.get("refund_price")!=0:return out
    if cp.get("in_sale_refund_to_c_fee") not in (None,0):return out
    def fill(dst,src,keys):
        for k in keys:
            if dst.get(k) is None and actual_cents(src.get(k)):
                dst[k]=src[k]
    # Never replace an explicit payment method/channel, actual customer
    # collection, store settlement, refund or tip. A legacy validator must
    # still prove its complete contract against the signed original.
    fill(cp,op,("order_price","items_discount","delivery_discount",
               "delivery_price","store_charged_delivery_price","real_price","real_pay_price"))
    of=op.get("others_fees");cf=cp.get("others_fees")
    if isinstance(of,dict) and isinstance(cf,dict):
        fill(cf,of,("service_price","coupon_discount"))
    # field() may select equal duplicate containers; update both to preserve
    # the existing strict envelope consistency check.
    if isinstance(d.get("price"),dict):d["price"]=copy.deepcopy(cp)
    if isinstance(i.get("price"),dict):i["price"]=copy.deepcopy(cp)
    return out
