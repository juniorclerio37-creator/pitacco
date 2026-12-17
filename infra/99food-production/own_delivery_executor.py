"""Staged own-fleet executor. Requires a trusted durable adapter; no scheduler.

The adapter must atomically bind actor, order, delivery, courier, action and
current commercial/production gates. Never persist a PIN or the request body.
A failed or ambiguous POST must remain reserved for GET-only reconciliation.
"""
import time
from own_delivery_plan import plan_own_delivery, valid_uuid, confirmation
from project_order import project
from verify_event import exact_id
from shop_scope import LEGACY_SCOPE


def execute_own_delivery(delivery_id, actor_id, action, adapter, *,
                         enabled=False, code=None, clock=time.time, scope=LEGACY_SCOPE):
    if enabled is not True:
        return {"status":"disabled"}
    if getattr(adapter,"scope",LEGACY_SCOPE)!=scope:raise ValueError("adapter_scope")
    if not valid_uuid(delivery_id) or not valid_uuid(actor_id):
        raise ValueError("invalid_scope")
    if action not in ("dispatch","track","verify_code"):
        raise ValueError("unknown_action")
    state=adapter.load(delivery_id,actor_id,action)
    if not isinstance(state,dict) or state.get("delivery",{}).get("id")!=delivery_id:
        return {"status":"blocked"}
    if scope!=LEGACY_SCOPE and (state.get("order",{}).get("receipt",{}).get("marketplace_connection_id")!=scope.connection_id or state["order"].get("store_id")!=scope.store_id):
        return {"status":"blocked"}
    oid=exact_id(state["order"]["receipt"]["external_order_id"])
    start=clock()
    response=adapter.detail(oid)
    now=clock()
    if not 0<=now-start<=25:
        return {"status":"deferred"}
    lifecycle=getattr(adapter,'lifecycle',None) if scope!=LEGACY_SCOPE else None
    def projection(response):
        return lifecycle(response,oid) if lifecycle is not None else project(response,oid,scope=scope)
    plan=plan_own_delivery(state,response,action,now=int(now),code=code,scope=scope,lifecycle=lifecycle)
    before_status=projection(response)["provider_status"]
    # No request parameters (especially the PIN) are passed to journal methods.
    expected=state["order"]["receipt"]["provider_status"]
    reservation=adapter.reserve(delivery_id,actor_id,action,expected)
    if not valid_uuid(reservation):
        # No POST was made by this invocation. Match the primary PIN
        # contract; durable recovery still precedes every later attempt.
        return {"status":"not_sent" if action=="verify_code" else "review"}
    try:
        if adapter.can_send(reservation,delivery_id,actor_id,action,expected) is not True or not 0<=clock()-now<=25:
            adapter.record(reservation,"review",None)
            return {"status":"review"}
        ack=adapter.send(reservation,plan["path"],plan["params"])
    except Exception:
        adapter.record(reservation,"uncertain",None)
        return {"status":"review"}
    # Only the specific negative PIN response observed in sandbox, with
    # independent unchanged official state, permits a new user attempt.
    if action=="verify_code" and isinstance(ack,dict) and type(ack.get("errno")) is int and ack["errno"]==12040:
        try:
            start=clock()
            current=projection(adapter.detail(oid))
            if 0<=clock()-start<=25 and current["mode"]=="own" and current["provider_status"]==before_status and before_status in (400,500) and expected in (400,500):
                if adapter.reject_invalid_code(reservation,before_status,12040) is True:
                    return {"status":"invalid_code"}
        except Exception:
            pass
        adapter.record(reservation,"uncertain",None)
        return {"status":"review"}
    if not isinstance(ack,dict) or type(ack.get("errno")) is not int or ack["errno"]!=0:
        adapter.record(reservation,"uncertain",None)
        return {"status":"review"}
    if adapter.record(reservation,"acknowledged",0) is not True:
        return {"status":"review"}
    if action=="track":
        # A GPS acknowledgement is not evidence of arrival.
        return {"status":"acknowledged"} if adapter.commit_track(reservation) is True else {"status":"review"}
    try:
        start=clock()
        after=adapter.detail(oid)
        if not 0<=clock()-start<=25 or confirmation(action,ack,after,oid,scope=scope,lifecycle=lifecycle)!="confirmed":
            return {"status":"review"}
        status=projection(after)["provider_status"]
    except Exception:
        # Preserve positive acknowledgement for a later GET-only recovery.
        return {"status":"review"}
    if adapter.commit(reservation,delivery_id,actor_id,action,status) is not True:
        return {"status":"review"}
    return {"status":"confirmed","provider_status":status}


def recover_own_delivery(delivery_id, actor_id, adapter, *, enabled=False, clock=time.time, scope=LEGACY_SCOPE):
    """Recover only a durable positive PIN acknowledgement, using GET alone.

    The trusted adapter authenticates the actor and returns only a matching
    reservation. Commit independently checks its scope, payment and custody.
    """
    if enabled is not True:
        return {"status":"disabled"}
    if getattr(adapter,"scope",LEGACY_SCOPE)!=scope:raise ValueError("adapter_scope")
    if not valid_uuid(delivery_id) or not valid_uuid(actor_id):
        raise ValueError("invalid_scope")
    evidence=adapter.recovery_context(delivery_id,actor_id)
    if not isinstance(evidence,dict):
        return {"status":"blocked"}
    if evidence.get("delivery_id")!=delivery_id or evidence.get("actor_id")!=actor_id:
        return {"status":"blocked"}
    if scope!=LEGACY_SCOPE and (evidence.get("connection_id")!=scope.connection_id or evidence.get("store_id")!=scope.store_id):
        return {"status":"blocked"}
    if evidence.get("state")=="committed" and evidence.get("proof_confirmed") is True:
        return {"status":"confirmed","provider_status":600}
    if (evidence.get("action")!="verify_code" or evidence.get("state")!="acknowledged"
        or type(evidence.get("provider_errno")) is not int or evidence["provider_errno"]!=0
        or not valid_uuid(evidence.get("id"))):
        return {"status":"review"}
    try:
        oid=exact_id(evidence["external_order_id"])
        start=clock()
        response=adapter.detail(oid)
        lifecycle=getattr(adapter,'lifecycle',None) if scope!=LEGACY_SCOPE else None
        current=lifecycle(response,oid) if lifecycle is not None else project(response,oid,scope=scope)
        if not 0<=clock()-start<=25 or current["mode"]!="own" or current["provider_status"]!=600:
            return {"status":"review"}
        if adapter.commit(evidence["id"],delivery_id,actor_id,"verify_code",600) is True:
            return {"status":"confirmed","provider_status":600}
    except Exception:
        pass
    return {"status":"review"}

