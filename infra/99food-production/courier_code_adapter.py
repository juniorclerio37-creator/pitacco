"""Host-only binding of the production courier executor to durable SQL evidence.
No network listener. The caller must supply a server-authenticated actor.
"""
import time
import re
from own_delivery_plan import VERIFY,DISPATCH,TRACK,valid_uuid
from own_delivery_executor import execute_own_delivery,recover_own_delivery
from shop_scope import LEGACY_SCOPE

class CourierCodeAdapter:
    def __init__(self,db,reader,writer,delivery,actor,clock=time.time,*,action="verify_code",scope=LEGACY_SCOPE):
        self.scope=scope
        if any(getattr(x,"scope",LEGACY_SCOPE)!=scope for x in (db,reader,writer)):
            raise ValueError("adapter_scope")
        if action not in ("verify_code","dispatch","track"):raise ValueError("action")
        self.action=action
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

    def matches_delivery(self,delivery,actor,action="verify_code"):
        return (delivery,actor,action)==(self.delivery,self.actor,self.action)

    def load(self,delivery,actor,action):
        if not self.matches_delivery(delivery,actor,action):return None
        if action=="verify_code":
            state=self.db.load_own_code(delivery,actor)
        else:
            state=self.db.load_own_logistics(delivery,actor,action)
            if isinstance(state,dict) and action=="dispatch":
                # Same Brazilian phone/name normalization as the deployed
                # sandbox departure adapter; use only persisted identity.
                c=state["courier"]
                name=" ".join((c.get("name") or "").split())
                parts=name.split(" ")
                phone=re.sub(r"[()\s.\-]","",c.get("phone") or "")
                if re.fullmatch(r"\+55\d{10,11}",phone):phone=phone[3:]
                elif re.fullmatch(r"55\d{10,11}",phone):phone=phone[2:]
                if len(parts)<2 or not re.fullmatch(r"\d{10,11}",phone):raise ValueError("courier_identity_incomplete")
                c["provider_info"]={"courier_name":name,"courier_first_name":parts[0],
                    "courier_last_name":" ".join(parts[1:]),"courier_phone_code":"+55","courier_phone":phone}
        if isinstance(state,dict):
            if self.scope!=LEGACY_SCOPE:
                o=state.get("order",{})
                if o.get("store_id")!=self.scope.store_id or o.get("receipt",{}).get("marketplace_connection_id")!=self.scope.connection_id:
                    return None
            self.oid=state["order"]["receipt"]["external_order_id"]
        return state

    def recovery_context(self,delivery,actor):
        if not self.matches_delivery(delivery,actor):return None
        evidence=self.db.recover_own_code(delivery,actor)
        if isinstance(evidence,dict):
            if self.scope!=LEGACY_SCOPE and (evidence.get("store_id")!=self.scope.store_id or evidence.get("connection_id")!=self.scope.connection_id):
                raise ValueError("recovery_scope")
            self.oid=evidence["external_order_id"]
            self.reservation=evidence["id"]
        return evidence

    def lifecycle(self,response,oid):
        from scoped_lifecycle_projection import project_admitted_lifecycle
        return project_admitted_lifecycle(response,oid,scope=self.scope,lookup=lambda order,rid:self.db.operational_lifecycle_identity(order,rid))

    def detail(self,oid):
        if self.oid is None or str(oid)!=str(self.oid):raise ValueError("order_scope")
        response=self.reader.detail(oid)
        self.observed=int(self.clock())
        return response

    def reserve(self,delivery,actor,action,expected):
        if self.reservation is not None or not self.matches_delivery(delivery,actor,action):return None
        self.reservation=self.db.reserve_own(delivery,actor,action,expected)
        self.expected=expected
        return self.reservation

    def can_send(self,reservation,delivery,actor,action,expected):
        self.authorized_send=(valid_uuid(reservation) and reservation==self.reservation
            and self.matches_delivery(delivery,actor,action) and expected==self.expected
            and not self.sent and self.db.can_send_own(reservation,delivery,actor,action,expected) is True)
        return self.authorized_send

    def send(self,reservation,path,params):
        if not self.authorized_send or self.sent or reservation!=self.reservation or path!={"verify_code":VERIFY,"dispatch":DISPATCH,"track":TRACK}[self.action] or str(params.get("order_id"))!=str(self.oid):
            raise ValueError("reservation_scope")
        self.sent=True
        self.authorized_send=False
        return self.writer.send(path,params)

    def record(self,reservation,state,errno):
        if reservation!=self.reservation:raise ValueError("reservation_scope")
        return self.db.record_own(reservation,state,errno)

    def reject_invalid_code(self,reservation,expected,errno):
        if not self.sent or reservation!=self.reservation or expected not in (400,500) or self.expected not in (400,500):return False
        return self.db.reject_own_code(reservation,expected,errno)

    def commit(self,reservation,delivery,actor,action,status):
        if reservation!=self.reservation or not self.matches_delivery(delivery,actor,action) or self.observed is None:return False
        if action=="verify_code" and status==600:
            return self.db.commit_own_code(reservation,delivery,actor,status,self.observed)
        if action=="dispatch" and status in (400,500):
            return self.db.commit_own_dispatch(reservation,delivery,actor,status,self.observed)
        return False

    def commit_track(self,reservation):
        if self.action!="track" or reservation!=self.reservation or not self.sent:return False
        return self.db.commit_own_track(reservation)

def courier_code(delivery,actor,db,reader,writer,*,enabled=False,code=None,clock=time.time,scope=LEGACY_SCOPE):
    if enabled is not True:return {"status":"disabled"}
    adapter=CourierCodeAdapter(db,reader,writer,delivery,actor,clock,scope=scope)
    # Recovery comes before any new attempt. A pending or uncertain send
    # never becomes a second POST, even if the user enters another PIN.
    evidence=adapter.recovery_context(delivery,actor)
    if evidence is not None:
        return recover_own_delivery(delivery,actor,adapter,enabled=True,clock=clock,scope=scope)
    if code is None:
        return {"status":"ready" if adapter.load(delivery,actor,"verify_code") else "blocked"}
    return execute_own_delivery(delivery,actor,"verify_code",adapter,enabled=True,code=code,clock=clock,scope=scope)
