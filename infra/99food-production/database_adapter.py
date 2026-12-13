"""Host-only adapter for the installed self-hosted PostgreSQL.
No SQL or credentials are accepted from the network. The root operator uses
the existing Docker database access; never run this in the public receiver.
"""
import json
import re
import subprocess
import uuid
from verify_event import APP_SHOP_ID

def uid(value):
    if not isinstance(value,str) or str(uuid.UUID(value))!=value:
        raise ValueError("invalid_uuid")
    return "'"+value+"'::uuid"

class Database:
    def __init__(self,run=subprocess.run):
        self.run=run
    def query(self,sql):
        if not sql.startswith("SELECT ") or ";" in sql:
            raise ValueError("invalid_statement")
        try:
            p=self.run(["docker","exec","-i","-e",
                "PGOPTIONS=-c statement_timeout=8000 -c lock_timeout=2000",
                "supabase-db","psql","-X","-w","-qAt","-U","postgres","-d","postgres","-v","ON_ERROR_STOP=1"],
                input=sql+"\n",text=True,capture_output=True,timeout=12,check=True)
            return json.loads(p.stdout)
        except Exception:
            raise RuntimeError("database_unavailable") from None

    def preflight(self):
        return self.query("SELECT jsonb_build_object('enabled',coalesce((SELECT enabled AND actions_enabled FROM pitacco_private.food99_production_pilot WHERE store_id="+uid(APP_SHOP_ID)+"),false),'orders_blocked',pitacco_private.control_store_order_gate("+uid(APP_SHOP_ID)+")->>'orders_blocked','plan_access',pitacco_private.control_store_order_gate("+uid(APP_SHOP_ID)+")->>'plan_access')")

    def next_action(self):
        return self.query("SELECT coalesce((SELECT jsonb_build_object('id',q.id,'action',q.action,'automatic',q.actor_id IS NULL,'local',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'request_id',o.request_id,'status',o.status,'preparation_status',o.preparation_status,'receipt',jsonb_build_object('external_order_id',o.receipt->'external_order_id','environment',o.receipt->'environment','provider_app_id',o.receipt->'provider_app_id','provider_shop_id',o.receipt->'provider_shop_id','provider_app_shop_id',o.receipt->'provider_app_shop_id','is_test',o.receipt->'is_test','test',o.receipt->'test','provider_sandbox',o.receipt->'provider_sandbox','logistics',o.receipt->'logistics','provider_status',o.receipt->'provider_status'))) FROM pitacco_private.food99_production_actions q JOIN public.orders o ON o.id=q.order_id AND o.store_id=q.store_id WHERE q.store_id="+uid(APP_SHOP_ID)+" AND q.state='queued' AND q.action IN ('confirm','ready') AND pitacco_private.food99_production_can_send(q.id,false) ORDER BY CASE WHEN q.action='confirm' THEN 0 ELSE 1 END,q.created_at,q.id LIMIT 1),'null'::jsonb)")
    def enqueue_auto(self):
        return self.query("SELECT coalesce(pitacco_private.food99_production_enqueue_auto(),'null'::jsonb)")
    def can_send(self,id,reserved):
        if type(reserved) is not bool:raise ValueError("invalid_phase")
        return self.query("SELECT to_jsonb(pitacco_private.food99_production_can_send("+uid(id)+","+str(reserved).lower()+"))")
    def reserve(self,id):
        return self.query("SELECT to_jsonb(pitacco_private.food99_production_reserve("+uid(id)+"))")
    def record(self,id,state,errno):
        if state not in ("acknowledged","uncertain","review") or errno not in (None,0):
            raise ValueError("invalid_record")
        return self.query("SELECT to_jsonb(pitacco_private.food99_production_record("+uid(id)+",'"+state+"',"+("NULL" if errno is None else "0")+"))")
    def commit(self,id,status):
        if type(status) is not int or status not in (200,400,500):
            raise ValueError("invalid_status")
        return self.query("SELECT to_jsonb(pitacco_private.food99_production_commit_preparation("+uid(id)+","+str(status)+"))")

    def admission_enabled(self):
        return self.query("SELECT to_jsonb(coalesce((SELECT enabled FROM pitacco_private.food99_production_pilot WHERE store_id="+uid(APP_SHOP_ID)+"),false))")
    def admit(self,store,request,digest,timestamp,receipt):
        # Use only a base64 alphabet for the JSON transport to SQL. No PII
        # in arguments or stdout. SQL remains private to the host worker.
        import base64
        if store!=APP_SHOP_ID or not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest):
            raise ValueError("invalid_scope")
        if type(timestamp) is not int or not 0<timestamp<=253402300799:
            raise ValueError("invalid_timestamp")
        # Do not submit customer payloads if server SQL logging is enabled.
        # Checking these settings does not require changing privileged GUCs.
        policy=self.query("SELECT jsonb_build_object('statement',current_setting('log_statement'),'duration',current_setting('log_min_duration_statement'),'sample',current_setting('log_min_duration_sample',true),'error',current_setting('log_min_error_statement'))")
        if policy.get("statement")!="none" or policy.get("duration")!="-1" or policy.get("sample") not in (None,"-1") or policy.get("error")!="panic":
            raise RuntimeError("database_payload_logging_not_safe")
        raw=json.dumps(receipt,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()
        if not 0<len(raw)<=1048576:raise ValueError("invalid_receipt")
        payload=base64.b64encode(raw).decode("ascii")
        return self.query("SELECT pitacco_private.food99_production_admit("+uid(store)+","+uid(request)+",'"+digest+"',"+str(timestamp)+",convert_from(decode('"+payload+"','base64'),'UTF8')::jsonb)")
    def admitted(self,order_id,request_id):
        from verify_event import exact_id
        oid=exact_id(order_id)
        return self.query("SELECT to_jsonb(exists(select 1 from pitacco_private.food99_production_admissions where store_id="+uid(APP_SHOP_ID)+" and provider_order_id='"+oid+"' and request_id="+uid(request_id)+"))")
