"""Recover acknowledged preparation actions with official reads only."""
import time
from own_delivery_plan import valid_uuid
from project_order import request_id
from verify_event import exact_id
from shop_scope import LEGACY_SCOPE

def cycle(inbox,db,reader,*,scope,clock=time.time):
    if scope==LEGACY_SCOPE or any(getattr(x,"scope",None)!=scope for x in (inbox,db,reader)):
        raise ValueError("recovery_scope")
    rows=db.acknowledged_preparation_candidates()
    if not isinstance(rows,list) or len(rows)>500:raise ValueError("recovery_candidates")
    row=inbox.reserve_native_recovery(rows,int(clock()),60,lane="preparation")
    if row is None:return {"status":"empty"}
    oid=exact_id(row["oid"]);action=row["action"];jid=row["id"]
    if not valid_uuid(jid) or row["rid"]!=request_id(oid,scope=scope) or action not in ("confirm","ready"):
        raise ValueError("preparation_identity")
    if db.admitted(oid,row["rid"]) is not True:return {"status":"review"}
    start=clock()
    from scoped_lifecycle_projection import project_admitted_lifecycle
    def read():
        return project_admitted_lifecycle(reader.detail(oid),oid,scope=scope,
            lookup=lambda order,req:db.operational_lifecycle_identity(order,req))
    first=read()
    second=read()
    if not 0<=clock()-start<=25:return {"status":"deferred"}
    def evidence(p):
        return (p["provider_status"],p["logistics"],str(p["order_index"]))
    a,b=evidence(first),evidence(second)
    if a!=b or a[1:]!=(row["logistics"],row["number"]):
        return {"status":"review"}
    if a[0] not in ((200,) if action=="confirm" else (200,400,500)):
        return {"status":"review"}
    if db.commit(jid,a[0]) is not True:return {"status":"review"}
    return {"status":"confirmed","provider_status":a[0]}
