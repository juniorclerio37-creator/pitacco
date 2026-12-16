"""Production preparation/cancellation executor, disabled unless explicitly enabled.

Adapter contract: authorize and load an admitted order, recheck policy and
persist a unique reservation before sending. Never retry a provider mutation
after a timeout or uncertain result. No default network transport is supplied.
"""
from project_order import project, request_id, CANCELLED
from verify_event import APP_ID, APP_SHOP_ID, SHOP_ID, exact_id
from shop_scope import LEGACY_SCOPE

REASONS={1010,1020,1030,1040,1050,1060,1070,1071,1072,1073,1074,1080}
OWN_REASONS={1060,1071,1072}


def plan_action(p, action, reason_id=None, reason=None):
    if p["environment"]!="production" or p["terminal"]:
        raise ValueError("action_scope")
    status=p["provider_status"]
    params={"order_id":int(exact_id(p["order_id"]))}
    if action=="confirm" and status==100:
        path="/v1/order/order/confirm"
    elif action=="ready" and status==200:
        path="/v1/order/order/ready"
    elif action=="cancel" and status in (100,200,400,500):
        if type(reason_id) is not int or reason_id not in REASONS or (reason_id in OWN_REASONS and p["mode"]!="own"):
            raise ValueError("invalid_reason")
        if reason is not None and (not isinstance(reason,str) or len(reason)>200):
            raise ValueError("invalid_description")
        if reason_id==1080 and not (reason and reason.strip()):
            raise ValueError("description_required")
        params["reason_id"]=reason_id
        if reason and reason.strip(): params["reason"]=reason.strip()
        path="/v1/order/order/cancel"
    else:
        raise ValueError("action_state")
    return path,params


def execute(local, action, adapter, *, enabled=False, automatic=False, reason_id=None, reason=None, scope=LEGACY_SCOPE):
    if enabled is not True:
        return {"status":"disabled"}
    if getattr(adapter,"scope",LEGACY_SCOPE)!=scope:
        raise ValueError("adapter_scope")
    r=local.get("receipt") or {}
    oid=exact_id(r.get("external_order_id"))
    if (local.get("source")!="99food" or local.get("store_id")!=scope.store_id
        or local.get("request_id")!=request_id(oid,scope=scope) or r.get("environment")!="production"
        or r.get("provider_app_id")!=scope.app_id or r.get("provider_shop_id")!=scope.shop_id
        or r.get("provider_app_shop_id")!=scope.app_shop_id
        or any(r.get(k) is not False for k in ("is_test","test","provider_sandbox"))):
        raise ValueError("local_scope")
    if scope!=LEGACY_SCOPE and r.get("marketplace_connection_id")!=scope.connection_id:
        raise ValueError("connection_scope")
    if automatic and action!="confirm": raise ValueError("automatic_action")
    if adapter.authorize(local,action,automatic) is not True:
        return {"status":"blocked"}
    def projection(response):
        if scope!=LEGACY_SCOPE and hasattr(adapter,"lifecycle"):
            return adapter.lifecycle(response,oid)
        return project(response,oid,scope=scope)
    before=projection(adapter.detail(oid))
    if before["logistics"]!=r.get("logistics") or before["provider_status"]!=r.get("provider_status"):
        return {"status":"review"}
    if action=="confirm" and local.get("status")!="pending":
        return {"status":"review"}
    if action=="ready" and (local.get("status")!="accepted" or local.get("preparation_status")!="preparing"):
        return {"status":"review"}
    path,params=plan_action(before,action,reason_id,reason)
    reservation=adapter.reserve(local,action,before["provider_status"],automatic)
    if not reservation: return {"status":"review"}
    try:
        if adapter.authorize(local,action,automatic) is not True:
            adapter.record(reservation,"review",None)
            return {"status":"review"}
        ack=adapter.send(path,params)
    except Exception:
        adapter.record(reservation,"uncertain",None)
        return {"status":"review"}
    if not isinstance(ack,dict) or type(ack.get("errno")) is not int or ack["errno"]!=0 or (action in ("confirm","cancel") and ack.get("data") is not True):
        adapter.record(reservation,"uncertain",None)
        return {"status":"review"}
    if adapter.record(reservation,"acknowledged",0) is not True:
        return {"status":"review"}
    try:
        after=projection(adapter.detail(oid))
    except Exception:
        return {"status":"review"}
    status=after["provider_status"]
    if after["mode"]!=before["mode"]:
        return {"status":"review"}
    if action=="confirm" and status==200:
        transition={"status":"accepted","preparation_status":"preparing"}
    elif action=="ready" and status in (200,400,500):
        # Acknowledged Ready is NOT proof of actual pickup or arrival.
        transition={"status":"accepted","preparation_status":"ready","preserve_courier_custody":True}
    elif action=="cancel" and status in CANCELLED:
        transition={"status":"cancelled","preserve_courier_custody":True,"refund_review_required":True}
    else:
        return {"status":"review"}
    if adapter.commit(reservation,local,status,transition) is not True:
        return {"status":"review"}
    return {"status":"confirmed","provider_status":status}
