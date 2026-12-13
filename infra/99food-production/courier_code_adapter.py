"""Host-only binding of the production courier executor to durable SQL evidence.
No network listener. The caller must supply a server-authenticated actor.
"""
import time
from own_delivery_plan import VERIFY,valid_uuid
from own_delivery_executor import execute_own_delivery,recover_own_delivery

class CourierCodeAdapter:
    def __init__(self,db,reader,writer,delivery,actor,clock=time.time):
        if not valid_uuid(delivery) or not valid_uuid(actor):
            raise ValueError("invalid_scope")
        self.db,self.reader,self.writer=db,reader,writer
        self.delivery,self.actor,self.clock=delivery,actor,clock
        self.reservation=None
        self.authorized_send=False
        self.sent=False
        self.expected=None
        self.oid=None
        self.observed=None

    def scope(self,delivery,actor,action="verify_code"):
        return (delivery,actor,action)==(self.delivery,self.actor,"verify_code")

    def load(self,delivery,actor,action):
        if not self.scope(delivery,actor,action):return None
        state=self.db.load_own_code(delivery,actor)
        if isinstance(state,dict):
            self.oid=state["order"]["receipt"]["external_order_id"]
        return state

    def recovery_context(self,delivery,actor):
        if not self.scope(delivery,actor):return None
        evidence=self.db.recover_own_code(delivery,actor)
        if isinstance(evidence,dict):
            self.oid=evidence["external_order_id"]
            self.reservation=evidence["id"]
        return evidence

    def detail(self,oid):
        if self.oid is None or str(oid)!=str(self.oid):raise ValueError("order_scope")
        response=self.reader.detail(oid)
        self.observed=int(self.clock())
        return response

    def reserve(self,delivery,actor,action,expected):
        if self.reservation is not None or not self.scope(delivery,actor,action):return None
        self.reservation=self.db.reserve_own(delivery,actor,action,expected)
        self.expected=expected
        return self.reservation

    def can_send(self,reservation,delivery,actor,action,expected):
        self.authorized_send=(valid_uuid(reservation) and reservation==self.reservation
            and self.scope(delivery,actor,action) and expected==self.expected
            and not self.sent and self.db.can_send_own(reservation,delivery,actor,action,expected) is True)
        return self.authorized_send

    def send(self,reservation,path,params):
        if not self.authorized_send or self.sent or reservation!=self.reservation or path!=VERIFY or str(params.get("order_id"))!=str(self.oid):
            raise ValueError("reservation_scope")
        self.sent=True
        self.authorized_send=False
        return self.writer.send(path,params)

    def record(self,reservation,state,errno):
        if reservation!=self.reservation:raise ValueError("reservation_scope")
        return self.db.record_own(reservation,state,errno)

    def reject_invalid_code(self,reservation,expected,errno):
        if not self.sent or reservation!=self.reservation or expected!=self.expected:return False
        return self.db.reject_own_code(reservation,expected,errno)

    def commit(self,reservation,delivery,actor,action,status):
        if reservation!=self.reservation or not self.scope(delivery,actor,action) or status!=600 or self.observed is None:return False
        return self.db.commit_own_code(reservation,delivery,actor,status,self.observed)

def courier_code(delivery,actor,db,reader,writer,*,enabled=False,code=None,clock=time.time):
    if enabled is not True:return {"status":"disabled"}
    adapter=CourierCodeAdapter(db,reader,writer,delivery,actor,clock)
    # Recovery comes before any new attempt. A pending or uncertain send
    # never becomes a second POST, even if the user enters another PIN.
    evidence=adapter.recovery_context(delivery,actor)
    if evidence is not None:
        return recover_own_delivery(delivery,actor,adapter,enabled=True,clock=clock)
    if code is None:
        return {"status":"ready" if adapter.load(delivery,actor,"verify_code") else "blocked"}
    return execute_own_delivery(delivery,actor,"verify_code",adapter,enabled=True,code=code,clock=clock)
