"""Recover official own-fleet completion independently of PIN acknowledgements.

Read-only provider access; never infer a PIN, collect money or replay a write.
The database transition independently rechecks the immutable binding, custody,
return state and official observation freshness.
"""
import time
from project_order import request_id
from scoped_lifecycle_projection import project_admitted_lifecycle
from own_delivery_plan import valid_uuid
from verify_event import exact_id
from shop_scope import LEGACY_SCOPE

def cycle(inbox,db,reader,*,scope,clock=time.time):
    if scope==LEGACY_SCOPE or any(getattr(x,"scope",None)!=scope for x in (inbox,db,reader)):
        raise ValueError("external_completion_scope")
    if db.admission_enabled() is not True:
        return {"status":"disabled"}
    rows=db.external_completion_candidates()
    if not isinstance(rows,list) or len(rows)>500:
        raise ValueError("external_completion_candidates")
    row=inbox.reserve_native_recovery(rows,int(clock()),20,lane="external_completion")
    if row is None:return {"status":"empty"}
    oid=exact_id(row["oid"]);rid=row["rid"];delivery=row["delivery_id"]
    if not valid_uuid(delivery) or rid!=request_id(oid,scope=scope) or db.admitted(oid,rid) is not True:
        return {"status":"review"}
    started=clock()
    def evidence():
        p=project_admitted_lifecycle(reader.detail(oid),oid,scope=scope,
                lookup=lambda o,r:db.operational_lifecycle_identity(o,r))
        return p["provider_status"],p["mode"],str(p["order_index"])
    first=evidence()
    if first[1:]!=("own",row["number"]):return {"status":"review"}
    if first[0]!=600:return {"status":"active"}
    second=evidence();observed=clock()
    if first!=second or not 0<=observed-started<=25:
        return {"status":"review"}
    if db.admission_enabled() is not True:
        return {"status":"disabled"}
    result=db.reconcile_external_completion(delivery,oid,rid,600,int(observed))
    if result not in ("completed","already_completed","review","not_found"):
        raise ValueError("external_completion_unconfirmed")
    return {"status":"review" if result=="not_found" else result}
