"""Bounded secondary own-fleet recovery from durable positive PIN acknowledgement.

No provider mutation capability. Never infer a PIN from official status 600.
The existing SQL commit rechecks courier identity, custody and payment.
"""
import time
from own_delivery_executor import recover_own_delivery
from own_delivery_plan import valid_uuid
from verify_event import exact_id
from shop_scope import LEGACY_SCOPE

class ReadOnlyRecovery:
    def __init__(self,db,reader,scope,clock,oid):
        self.db,self.reader,self.scope,self.clock=db,reader,scope,clock
        self.oid=oid
        self.observed=None
        self.evidence=None
    def recovery_context(self,delivery,actor):
        e=self.db.recover_own_code(delivery,actor)
        if not isinstance(e,dict) or exact_id(e.get("external_order_id"))!=self.oid:
            return None
        self.evidence=e
        return e
    def lifecycle(self,response,oid):
        from scoped_lifecycle_projection import project_admitted_lifecycle
        return project_admitted_lifecycle(response,oid,scope=self.scope,lookup=lambda order,rid:self.db.operational_lifecycle_identity(order,rid))

    def detail(self,oid):
        if exact_id(oid)!=self.oid:raise ValueError("recovery_order_scope")
        result=self.reader.detail(oid)
        self.observed=int(self.clock())
        return result
    def commit(self,reservation,delivery,actor,action,status):
        e=self.evidence
        if not e or (reservation,delivery,actor,action,status)!=(e["id"],e["delivery_id"],e["actor_id"],"verify_code",600) or self.observed is None:
            return False
        return self.db.commit_own_code(reservation,delivery,actor,status,self.observed)

def cycle(inbox,db,reader,*,scope,clock=time.time):
    if scope==LEGACY_SCOPE or any(getattr(x,"scope",None)!=scope for x in (inbox,db,reader)):
        raise ValueError("recovery_scope")
    rows=db.acknowledged_own_candidates()
    if not isinstance(rows,list) or len(rows)>500:raise ValueError("recovery_candidates")
    row=inbox.reserve_native_recovery(rows,int(clock()),60,lane="own_code")
    if row is None:return {"status":"empty"}
    oid=exact_id(row["oid"]);delivery=row["delivery_id"];actor=row["actor_id"]
    if not valid_uuid(delivery) or not valid_uuid(actor):raise ValueError("recovery_identity")
    return recover_own_delivery(delivery,actor,ReadOnlyRecovery(db,reader,scope,clock,oid),enabled=True,clock=clock,scope=scope)
