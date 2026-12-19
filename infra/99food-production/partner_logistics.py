"""Native marketplace logistics, separate from contracted 99Entrega jobs.
Read-only display projection; no delivery purchase, reassignment or cancellation.
"""
from verify_event import exact_id, APP_ID, APP_SHOP_ID
from lifecycle_projection import project_admitted_lifecycle as project

STATES={120:"courier_on_way",130:"courier_arrived",140:"in_delivery",
        150:"customer_arrived",160:"delivery_reported",
        170:"attention",180:"reassigning",190:"attention"}

def partner_status(event, response):
    if exact_id(event.get("app_id"))!=APP_ID or event.get("app_shop_id")!=APP_SHOP_ID:
        raise ValueError("event_scope")
    if event.get("type")!="deliveryStatus":
        raise ValueError("event_type")
    data=event["data"]
    oid=exact_id(data["order_id"])
    p=project(response,oid)
    if p["mode"]!="platform":
        return None
    status=data.get("delivery_status")
    if type(status) is not int or status not in STATES:
        raise ValueError("delivery_status")
    state=STATES[status]
    # A delayed logistics event must not override an official terminal status.
    if p["provider_status"]==600:
        state="delivered"
    elif p["terminal"]:
        state="attention"
    elif status==160:
        state="checking"
    return {"provider":"99food","kind":"native_marketplace",
            "state":state,"provider_delivery_status":status,
            "provider_order_status":p["provider_status"],"order_id":oid,
            "own_courier_eligible":False,"new_dispatch_allowed":False,
            "operational_write_allowed":False}
