"""Reconcile v4 external stages using scoped read-only official evidence."""
import time
from project_order import request_id
from scoped_lifecycle_projection import project_admitted_lifecycle
from verify_event import exact_id
from shop_scope import LEGACY_SCOPE

def cycle(inbox,db,reader,*,scope,clock=time.time):
    if scope==LEGACY_SCOPE or any(getattr(x,"scope",None)!=scope for x in (inbox,db,reader)):
        raise ValueError("external_stage_scope")
    rows=db.external_stage_candidates()
    if not isinstance(rows,list) or len(rows)>500:raise ValueError("external_stage_candidates")
    row=inbox.reserve_native_recovery(rows,int(clock()),60,lane="external_stage")
    if row is None:return {"status":"empty"}
    oid=exact_id(row["oid"]);rid=row["rid"]
    if rid!=request_id(oid,scope=scope) or db.admitted(oid,rid) is not True:
        return {"status":"review"}
    start=clock()
    def evidence():
        p=project_admitted_lifecycle(reader.detail(oid),oid,scope=scope,
                lookup=lambda o,r:db.operational_lifecycle_identity(o,r))
        return p["provider_status"],p["logistics"],str(p["order_index"])
    first=evidence();second=evidence();observed=clock()
    if not 0<=observed-start<=25 or first!=second or first[1:]!=(row["logistics"],row["number"]):
        return {"status":"review"}
    if first[0] not in (200,400,500):return {"status":"unchanged"}
    result=db.reconcile_external_stage(oid,rid,first[0],int(observed))
    if result not in ("advance_confirm","advance_ready","duplicate","review","review_stage","review_journal","not_admitted"):
        raise ValueError("external_stage_unconfirmed")
    return {"status":result}
