"""Scoped 99Food database transport. Candidate, not deployed.
Use the existing host Database._execute for the real transport; payloads
are bound and never put in argv. The supplied account is immutable and
must originate from the private authorized registry, not a webhook.
"""
import base64
import json
import re
import uuid
from dataclasses import dataclass

def uid(value):
    if not isinstance(value,str) or str(uuid.UUID(value))!=value:
        raise ValueError("invalid_uuid")
    return value

def provider_id(value):
    if not isinstance(value,str) or not re.fullmatch(r"[1-9][0-9]{0,18}",value) or int(value)>9223372036854775807:
        raise ValueError("invalid_provider_id")
    return value

@dataclass(frozen=True)
class Scope:
    connection_id: str
    store_id: str
    app_id: str
    shop_id: str
    app_shop_id: str
    def __post_init__(self):
        uid(self.connection_id);uid(self.store_id)
        provider_id(self.app_id);provider_id(self.shop_id)
        if not isinstance(self.app_shop_id,str) or not 1<=len(self.app_shop_id)<=200 or self.app_shop_id.strip()!=self.app_shop_id:
            raise ValueError("invalid_app_shop")

class ScopedDatabase:
    def __init__(self,scope,transport):
        if not isinstance(scope,Scope):raise ValueError("invalid_scope")
        self.scope=scope
        self._transport=transport
    def _args(self):
        return "'"+self.scope.connection_id+"'::uuid,'"+self.scope.store_id+"'::uuid"
    def _query(self,expression):
        # Only constant SQL templates and validated identifiers enter here.
        return self._transport.query("SELECT coalesce(to_jsonb("+expression+"),'null'::jsonb)")
    def registry_matches(self):
        rows=self._query("pitacco_private.marketplace_99food_runtime_registry_v2()")
        return isinstance(rows,list) and sum(1 for r in rows if isinstance(r,dict)
            and r.get("authorized") is True and r.get("environment")=="production"
            and all(r.get(k)==getattr(self.scope,k) for k in ("connection_id","store_id","app_id","shop_id","app_shop_id")))==1
    def admission_enabled(self):
        return self.registry_matches() and self._query("pitacco_private.marketplace_99food_admission_ready_v2("+self._args()+")") is True
    def operational_admission_enabled(self):
        if not self.admission_enabled():return False
        return self._query("(SELECT coalesce((SELECT operational_admission_enabled FROM pitacco_private.marketplace_99food_runtime_v2 WHERE connection_id='"+self.scope.connection_id+"'::uuid),false))") is True
    def admitted(self,order_id,request_id):
        provider_id(order_id);uid(request_id)
        return self._query("EXISTS(SELECT 1 FROM pitacco_private.food99_production_admissions a JOIN pitacco_private.marketplace_order_identity_v2 x ON x.order_id=a.order_id AND x.store_id=a.store_id AND x.external_order_id=a.provider_order_id WHERE a.store_id='"+self.scope.store_id+"'::uuid AND x.connection_id='"+self.scope.connection_id+"'::uuid AND a.request_id='"+request_id+"'::uuid AND a.provider_order_id='"+order_id+"')") is True
    def _receipt(self,store,request,digest,timestamp,receipt,operational):
        uid(request)
        if store!=self.scope.store_id or not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest):
            raise ValueError("invalid_scope")
        if type(timestamp) is not int or not 0<timestamp<=253402300799:raise ValueError("invalid_timestamp")
        if not isinstance(receipt,dict) or any(receipt.get(k)!=v for k,v in {
            "provider_app_id":self.scope.app_id,"provider_shop_id":self.scope.shop_id,
            "provider_app_shop_id":self.scope.app_shop_id,"source":"99food","environment":"production"}.items()):
            raise ValueError("receipt_scope")
        if any(receipt.get(k) is not False for k in ("is_test","test","provider_sandbox")) or set(receipt)&{"marketplace_connection_id","marketplace_identity"}:
            raise ValueError("receipt_identity")
        r=dict(receipt)
        if operational:
            if r.get("provider_operational_verified") is not True or r.get("provider_finance_state")!="unreconciled" or r.get("provider_payment_review") is not True:
                raise ValueError("invalid_operational_receipt")
            # Only absent/null monetary fields may be omitted. Never discard
            # an asserted amount, collection or verified-payment claim.
            for k in ("subtotal","discount","total","provider_merchant_rule_basis","delivery_fee_customer","courier_collection","provider_operational_payment_verified"):
                if k in r:
                    if r[k] is not None:raise ValueError("unexpected_financial_assertion")
                    del r[k]
        return r
    def _bound(self,fn,request,digest,timestamp,r):
        raw=json.dumps(r,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()
        if not 0<len(raw)<=1048576:raise ValueError("invalid_receipt_size")
        payload=base64.b64encode(raw).decode("ascii")
        from database_adapter import ADMISSION_LOG_SAFE
        values=(self.scope.connection_id,self.scope.store_id,request,digest,str(timestamp),payload)
        # Same connection privacy guard and extended protocol as live v4.
        script=("SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
                "\\gset\n\\if :safe\n"
                "SELECT pitacco_private."+fn+"($1::uuid,$2::uuid,$3::uuid,$4::text,$5::bigint,convert_from(decode($6::text,'base64'),'UTF8')::jsonb)\n"
                "\\bind "+" ".join("'"+v+"'" for v in values)+"\n"
                "\\g\n\\else\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\n")
        result=self._transport._execute(script,private_admission=True)
        if not isinstance(result,dict) or result.get("status") not in ("admitted","duplicate"):
            raise RuntimeError("database_admission_unconfirmed")
        return result
    def admit(self,store,request,digest,timestamp,receipt):
        r=self._receipt(store,request,digest,timestamp,receipt,False)
        if not self.admission_enabled():raise ValueError("account_disabled")
        return self._bound("marketplace_99food_admit_v2",request,digest,timestamp,r)
    def admit_operational(self,store,request,digest,timestamp,receipt):
        r=self._receipt(store,request,digest,timestamp,receipt,True)
        if not self.operational_admission_enabled():raise ValueError("account_disabled")
        return self._bound("marketplace_99food_admit_operational_v2",request,digest,timestamp,r)
    def preflight(self):
        if not self.registry_matches():return {"enabled":False}
        return self._query("pitacco_private.marketplace_99food_action_preflight_v2("+self._args()+")")
    def enqueue_auto(self):
        if not self.registry_matches():return None
        return self._query("pitacco_private.marketplace_99food_enqueue_auto_v2("+self._args()+")")
    def can_send(self,id,reserved):
        uid(id)
        if type(reserved) is not bool:raise ValueError("invalid_phase")
        return self.registry_matches() and self._query("pitacco_private.marketplace_99food_action_can_send_v2('"+id+"'::uuid,"+self._args()+","+str(reserved).lower()+")") is True
    def reserve(self,id):
        uid(id)
        return self.registry_matches() and self._query("pitacco_private.marketplace_99food_action_reserve_v2('"+id+"'::uuid,"+self._args()+")") is True
    def record(self,id,state,errno):
        uid(id)
        if state not in ("acknowledged","uncertain","review") or (state=="acknowledged" and (type(errno) is not int or errno!=0)) or (state!="acknowledged" and errno is not None):
            raise ValueError("invalid_record")
        return self._query("pitacco_private.marketplace_99food_action_record_v2('"+id+"'::uuid,"+self._args()+",'"+state+"',"+("NULL" if errno is None else "0")+")") is True
    def commit(self,id,status):
        uid(id)
        if type(status) is not int or status not in (200,400,500):raise ValueError("invalid_status")
        return self._query("pitacco_private.marketplace_99food_action_commit_v2('"+id+"'::uuid,"+self._args()+","+str(status)+")") is True
    def next_action(self,exclude=()):
        if not isinstance(exclude,(tuple,list)) or len(exclude)>4:raise ValueError("invalid_exclusions")
        if not self.registry_matches():return None
        excluded=" AND q.id NOT IN ("+",".join("'"+uid(x)+"'::uuid" for x in exclude)+")" if exclude else ""
        # Retain v4's retry ordering, retry timestamp and action filters.
        return self._query("(SELECT jsonb_build_object('id',q.id,'action',q.action,'automatic',q.actor_id IS NULL,'reason_id',q.reason_id,'reason',q.reason,'local',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'request_id',o.request_id,'status',o.status,'preparation_status',o.preparation_status,'receipt',jsonb_build_object('external_order_id',o.receipt->'external_order_id','environment',o.receipt->'environment','provider_app_id',o.receipt->'provider_app_id','provider_shop_id',o.receipt->'provider_shop_id','provider_app_shop_id',o.receipt->'provider_app_shop_id','is_test',o.receipt->'is_test','test',o.receipt->'test','provider_sandbox',o.receipt->'provider_sandbox','logistics',o.receipt->'logistics','provider_status',o.receipt->'provider_status','marketplace_connection_id',o.receipt->'marketplace_connection_id'))) FROM pitacco_private.food99_production_actions q JOIN public.orders o ON o.id=q.order_id AND o.store_id=q.store_id WHERE q.store_id='"+self.scope.store_id+"'::uuid AND q.state='queued' AND q.action IN ('confirm','ready','cancel') AND (q.preflight_retry_at IS NULL OR q.preflight_retry_at<=clock_timestamp()) AND pitacco_private.marketplace_99food_action_can_send_v2(q.id,"+self._args()+",false)"+excluded+" ORDER BY CASE WHEN q.action='confirm' THEN 0 ELSE 1 END,CASE WHEN q.preflight_retry_at IS NULL THEN 0 ELSE 1 END,q.created_at,q.id LIMIT 1)")
    def defer_preflight(self,id):
        uid(id)
        return self._query("CASE WHEN pitacco_private.marketplace_99food_action_bound_v2('"+id+"'::uuid,"+self._args()+") THEN pitacco_private.food99_defer_preflight('"+id+"'::uuid) ELSE false END") is True
    def reconcile_cancel(self,oid,request,status,observed):
        provider_id(oid);uid(request)
        if type(status) is not int or status not in (901,902,903,921,922,923,941,942,943,944,945,946,961,971,981) or type(observed) is not int or not 0<observed<=253402300799:
            raise ValueError("invalid_cancel_evidence")
        return self._query("pitacco_private.marketplace_99food_reconcile_cancel_v2("+self._args()+",'"+oid+"','"+request+"'::uuid,"+str(status)+","+str(observed)+")")
