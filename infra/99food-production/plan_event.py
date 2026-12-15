"""Read-only consumer plan, independently testable without real credentials.

Signed inbox metadata is only a trigger. Obtain fresh official details and
use their exact payment/price fields, never infer physical courier progress.
The result is a preview; not a write to public.orders or an ACK to 99Food.
"""
import hashlib
import json
from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID, exact_id, decode_event
from shop_scope import LEGACY_SCOPE
from project_order import project
from partner_logistics import partner_status


def plan_event(row, reader, *, scope=LEGACY_SCOPE):
    if getattr(reader,'scope',LEGACY_SCOPE)!=scope:raise ValueError('reader_scope')
    if row.get("app_id")!=scope.app_id or row.get("app_shop_id")!=scope.app_shop_id or row.get("shop_id")!=scope.shop_id:
        raise ValueError("event_scope")
    raw=row.get("payload")
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=row.get("body_sha256"):
        raise ValueError("event_integrity")
    event=decode_event(raw)
    if exact_id(event.get("app_id"))!=scope.app_id or event.get("app_shop_id")!=scope.app_shop_id or event.get("type")!=row.get("event_type"):
        raise ValueError("event_scope")
    kind=row["event_type"]
    if kind in ("shopStatus","autoOnlineResult"):
        return {"disposition":"store_observed","operational_write_allowed":False,
                "store":reader.store()}
    oid=exact_id(row.get("order_id"))
    if exact_id(event["data"]["order_id"])!=oid:
        raise ValueError("order_scope")
    response=reader.detail(oid)
    projection=project(response,oid,scope=scope)
    partner=partner_status(event,response,scope=scope) if kind=='deliveryStatus' else None
    # Even a signed Ready event plus provider 400 does NOT prove a local
    # pickup. Terminal conflicts and financial effects require reconciliation.
    if projection["terminal"]:
        disposition="terminal_review"
    elif projection["review"]:
        disposition="financial_review"
    else:
        disposition="preview"
    return {"disposition":disposition,"projection":projection,
            "operational_write_allowed":False,
            "never_infer_courier_departure":True,"partner_logistics":partner}
