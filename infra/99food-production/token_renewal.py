"""Production token renewal policy, deliberately not scheduled or enabled.
A durable refresh intent must precede the provider call. An ambiguous refresh
is recovered by GET only; never issue another refresh for that generation.
The host adapter must implement shared locking, signed auth and atomic cache.
"""
import time
from provider_reader import token_value
from verify_event import exact_id
from shop_scope import LEGACY_SCOPE

MARGIN=600
SETTLE=125
GET_INTERVAL=31

def validated(response,now,*,scope=LEGACY_SCOPE):
    if not isinstance(response,dict) or type(response.get("errno")) is not int or response["errno"]!=0:
        raise ValueError("token_response")
    d=response["data"]
    if exact_id(d["app_id"])!=scope.app_id or d["app_shop_id"]!=scope.app_shop_id:
        raise ValueError("token_scope")
    exp=d["token_expiration_time"]
    if type(exp) is not int or not now+30<exp<=253402300799:
        raise ValueError("token_expiry")
    return token_value(d["auth_token"]),exp

def renew(adapter,*,enabled=False,clock=time.time,scope=LEGACY_SCOPE):
    if enabled is not True:return {"status":"disabled"}
    if getattr(adapter,"scope",LEGACY_SCOPE)!=scope:return {"status":"review"}
    # All calls, including cache inspection and commit, must be under the
    # same exclusive auth lease. No order action is issued by this module.
    with adapter.lease() as acquired:
        if acquired is not True:return {"status":"busy"}
        try:
            cached=adapter.inspect()
            expiry=cached["expiry"]
            if type(expiry) is not int or expiry<0:raise ValueError("cache_expiry")
            intent=adapter.pending()
            now=int(clock())
            if intent is None and expiry>=now+MARGIN:
                return {"status":"current","expiry":expiry}
            if intent is not None:
                if type(intent.get("expiry")) is not int or type(intent.get("started")) is not int:
                    raise ValueError("intent")
                if now<intent["started"]+SETTLE:
                    return {"status":"settling"}
            if adapter.reserve_get(now,GET_INTERVAL) is not True:
                return {"status":"cooldown"}
            response=adapter.get()
            if response.get("errno")==10102:
                candidate=None
            else:
                candidate=validated(response,now,scope=scope)
            floor=max(expiry,intent["expiry"] if intent is not None else 0)
            if candidate is not None and (candidate[1]>floor or (intent is not None and expiry>intent['expiry'] and candidate[1]==expiry)):
                token,exp=candidate
                if adapter.verify_shop(token)!=scope.shop_id or adapter.commit(token,exp,intent) is not True:
                    return {"status":"review"}
                return {"status":"renewed","expiry":exp}
            if intent is not None:
                return {"status":"awaiting_new_token"}
            if candidate is not None and candidate[1]<expiry:
                return {"status":"review"}
            # The durable intent survives a crash before, during or after
            # refresh. Even a timeout cannot lead to an automatic resend.
            if adapter.reserve_refresh(expiry,now) is not True:
                return {"status":"busy"}
            result=adapter.refresh()
            if not isinstance(result,dict) or type(result.get("errno")) is not int or result["errno"]!=0 or result.get("data") is not True:
                return {"status":"review"}
            return {"status":"settling"}
        except Exception:
            return {"status":"review"}
