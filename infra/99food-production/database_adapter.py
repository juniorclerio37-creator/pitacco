"""Host-only adapter for the installed self-hosted PostgreSQL.
No SQL or credentials are accepted from the network. The root operator uses
the existing Docker database access; never run this in the public receiver.
"""
import json
import re
import subprocess
import uuid
from verify_event import APP_SHOP_ID
from shop_scope import ShopScope

# Restrict payload logging only on the short-lived admission connection.
# Do not alter server/role/database defaults or suppress ordinary errors.
BASE_PGOPTIONS="-c statement_timeout=8000 -c lock_timeout=2000"
ADMISSION_PGOPTIONS=BASE_PGOPTIONS+(
    " -c log_statement=ddl -c log_min_duration_statement=-1"
    " -c log_min_duration_sample=-1 -c log_parameter_max_length=0"
    " -c log_parameter_max_length_on_error=0 -c log_error_verbosity=terse"
    " -c pgaudit.log=none -c auto_explain.log_min_duration=-1"
)
ADMISSION_LOG_SAFE=(
    "session_user='postgres' AND current_user='postgres' "
    "AND NOT EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname=current_user AND rolsuper) "
    "AND current_setting('log_statement') IN ('none','ddl') "
    "AND current_setting('log_min_duration_statement')='-1' "
    "AND coalesce(current_setting('log_min_duration_sample',true),'-1')='-1' "
    "AND current_setting('log_parameter_max_length')='0' "
    "AND current_setting('log_parameter_max_length_on_error')='0' "
    "AND current_setting('log_error_verbosity')='terse' "
    "AND coalesce(current_setting('pgaudit.log',true),'none') IN ('','none') "
    "AND coalesce(current_setting('auto_explain.log_min_duration',true),'-1')='-1'"
)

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
        return self._execute(sql+"\n")

    def _execute(self,script,*,private_admission=False):
        # Supabase's local postgres role is not a superuser. Configure the
        # isolated connection at startup as the existing local Supabase
        # administrator, then drop session authorization BEFORE any payload.
        # ON_ERROR_STOP prevents the bound statement on any failed downgrade.
        if private_admission:
            script="SET SESSION AUTHORIZATION postgres;\n"+script
        try:
            p=self.run(["docker","exec","-i","-e",
                "PGOPTIONS="+(ADMISSION_PGOPTIONS if private_admission else BASE_PGOPTIONS),
                "supabase-db","psql","-X","-w","-qAt","-U",
                ("supabase_admin" if private_admission else "postgres"),"-d","postgres","-v","ON_ERROR_STOP=1"],
                input=script,text=True,capture_output=True,timeout=12,check=True)
            return json.loads(p.stdout)
        except Exception:
            raise RuntimeError("database_unavailable") from None

    def preflight(self):
        return self.query("SELECT jsonb_build_object('enabled',coalesce((SELECT enabled AND actions_enabled FROM pitacco_private.food99_production_pilot WHERE store_id="+uid(APP_SHOP_ID)+"),false),'orders_blocked',pitacco_private.control_store_order_gate("+uid(APP_SHOP_ID)+")->>'orders_blocked','plan_access',pitacco_private.control_store_order_gate("+uid(APP_SHOP_ID)+")->>'plan_access')")

    def next_action(self):
        return self.query("SELECT coalesce((SELECT jsonb_build_object('id',q.id,'action',q.action,'automatic',q.actor_id IS NULL,'reason_id',q.reason_id,'reason',q.reason,'local',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'request_id',o.request_id,'status',o.status,'preparation_status',o.preparation_status,'receipt',jsonb_build_object('external_order_id',o.receipt->'external_order_id','environment',o.receipt->'environment','provider_app_id',o.receipt->'provider_app_id','provider_shop_id',o.receipt->'provider_shop_id','provider_app_shop_id',o.receipt->'provider_app_shop_id','is_test',o.receipt->'is_test','test',o.receipt->'test','provider_sandbox',o.receipt->'provider_sandbox','logistics',o.receipt->'logistics','provider_status',o.receipt->'provider_status'))) FROM pitacco_private.food99_production_actions q JOIN public.orders o ON o.id=q.order_id AND o.store_id=q.store_id WHERE q.store_id="+uid(APP_SHOP_ID)+" AND NOT (o.receipt?'marketplace_connection_id') AND q.state='queued' AND q.action IN ('confirm','ready','cancel') AND pitacco_private.food99_production_can_send(q.id,false) ORDER BY CASE WHEN q.action='confirm' THEN 0 ELSE 1 END,q.created_at,q.id LIMIT 1),'null'::jsonb)")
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

    def reconcile_cancel(self,oid,request,status,observed):
        from verify_event import exact_id
        oid=exact_id(oid)
        from project_order import CANCELLED
        if type(status) is not int or status not in CANCELLED or type(observed) is not int or not 0<observed<=253402300799:
            raise ValueError("invalid_cancel_evidence")
        return self.query("SELECT pitacco_private.food99_production_reconcile_cancel('"+oid+"',"+uid(request)+","+str(status)+","+str(observed)+")")

    def partner_enabled(self):
        return self.query("SELECT to_jsonb(coalesce((SELECT enabled AND partner_status_enabled FROM pitacco_private.food99_production_pilot WHERE store_id="+uid(APP_SHOP_ID)+"),false))")

    def complete_native(self,oid,request,event,observed):
        from verify_event import exact_id
        oid=exact_id(oid)
        if any(type(x) is not int or not 0<x<=253402300799 for x in (event,observed)):
            raise ValueError("invalid_native_completion_timestamp")
        return self.query("SELECT to_jsonb(pitacco_private.food99_production_complete_native('"+oid+"',"+uid(request)+","+str(event)+","+str(observed)+"))")

    def record_partner(self,oid,request,event,delivery,status,observed):
        from verify_event import exact_id
        from project_order import CANCELLED
        from partner_logistics import STATES
        oid=exact_id(oid)
        if any(type(x) is not int or not 0<x<=253402300799 for x in (event,observed)):
            raise ValueError("invalid_partner_timestamp")
        if type(delivery) is not int or delivery not in STATES or type(status) is not int or status not in CANCELLED | {100,200,400,500,600}:
            raise ValueError("invalid_partner_status")
        return self.query("SELECT to_jsonb(pitacco_private.food99_production_record_partner('"+oid+"',"+uid(request)+","+str(event)+","+str(delivery)+","+str(status)+","+str(observed)+"))")

    def record_rider(self,oid,request,event,delivery,status,observed,name,phone):
        # Contact fields use the same privacy-protected bound transport as
        # admission. Never interpolate them into SQL or normal logs.
        import base64
        from verify_event import exact_id
        from partner_logistics import STATES
        from project_order import CANCELLED
        oid=exact_id(oid);uid(request)
        if any(type(x) is not int or not 0<x<=253402300799 for x in (event,observed)):
            raise ValueError("invalid_rider_timestamp")
        if type(delivery) is not int or delivery not in STATES or type(status) is not int or status not in CANCELLED | {100,200,400,500,600}:
            raise ValueError("invalid_rider_status")
        if any(x is not None and not isinstance(x,str) for x in (name,phone)):
            raise ValueError("invalid_contact")
        raw=json.dumps({"name":name,"phone":phone},ensure_ascii=False,separators=(",",":")).encode()
        if len(raw)>2048:raise ValueError("invalid_contact_length")
        payload=base64.b64encode(raw).decode("ascii")
        script=("SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
                "\\gset\n\\if :safe\n"
                "SELECT to_jsonb(pitacco_private.food99_production_record_rider($1::text,$2::uuid,$3::bigint,$4::integer,$5::integer,$6::bigint,(convert_from(decode($7::text,'base64'),'UTF8')::jsonb)->>'name',(convert_from(decode($7::text,'base64'),'UTF8')::jsonb)->>'phone'))\n"
                "\\bind '"+oid+"' '"+request+"' '"+str(event)+"' '"+str(delivery)+"' '"+str(status)+"' '"+str(observed)+"' '"+payload+"'\n"
                "\\g\n\\else\nSELECT to_jsonb('logging_blocked'::text);\n\\endif\n")
        result=self._execute(script,private_admission=True)
        if result=="logging_blocked":raise RuntimeError("database_payload_logging_not_safe")
        return result

    @staticmethod
    def _own_args(delivery,actor,action,expected):
        if action not in ("dispatch","track","verify_code") or type(expected) is not int or expected not in (200,400,500):
            raise ValueError("invalid_own_action")
        return uid(delivery)+","+uid(actor)+",'"+action+"',"+str(expected)

    def reserve_own(self,delivery,actor,action,expected):
        return self.query("SELECT to_jsonb(pitacco_private.food99_prod_own_reserve("+self._own_args(delivery,actor,action,expected)+"))")

    def can_send_own(self,reservation,delivery,actor,action,expected):
        return self.query("SELECT to_jsonb(pitacco_private.food99_prod_own_can_send("+uid(reservation)+","+self._own_args(delivery,actor,action,expected)+"))")

    def record_own(self,reservation,state,errno):
        if state not in ("acknowledged","uncertain","review") or (state=="acknowledged" and (type(errno) is not int or errno!=0)) or (state!="acknowledged" and errno is not None):
            raise ValueError("invalid_own_record")
        return self.query("SELECT to_jsonb(pitacco_private.food99_prod_own_record("+uid(reservation)+",'"+state+"',"+("NULL" if errno is None else "0")+"))")

    def reject_own_code(self,reservation,status,errno):
        if type(status) is not int or status not in (400,500) or type(errno) is not int or errno!=12040:
            raise ValueError("invalid_own_rejection")
        return self.query("SELECT to_jsonb(pitacco_private.food99_prod_own_reject_code("+uid(reservation)+","+str(status)+",12040))")

    def commit_own_track(self,reservation):
        return self.query("SELECT to_jsonb(pitacco_private.food99_prod_own_commit_track("+uid(reservation)+"))")

    def commit_own_dispatch(self,reservation,delivery,actor,status,observed):
        if type(status) is not int or status not in (400,500) or type(observed) is not int or not 0<observed<=253402300799:
            raise ValueError("invalid_dispatch_evidence")
        return self.query("SELECT to_jsonb(pitacco_private.food99_prod_own_commit_dispatch("+uid(reservation)+","+uid(delivery)+","+uid(actor)+","+str(status)+","+str(observed)+"))")

    def commit_own_code(self,reservation,delivery,actor,status,observed):
        if type(status) is not int or status!=600 or type(observed) is not int or not 0<observed<=253402300799:
            raise ValueError("invalid_code_evidence")
        return self.query("SELECT to_jsonb(pitacco_private.food99_prod_own_commit_code("+uid(reservation)+","+uid(delivery)+","+uid(actor)+",600,"+str(observed)+"))")

    def load_own_code(self,delivery,actor):
        # Host only. No customer address, PIN, courier phone or raw payload.
        return self.query("SELECT coalesce((SELECT jsonb_build_object('authorized',true,'admitted',true,'custody_confirmed',true,'return_active',false,'dispatch_confirmed',EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.delivery_id=d.id AND j.courier_id=d.courier_id AND j.action='dispatch' AND j.state='committed'), 'ready_after_departure',pitacco_private.food99_prod_ready_departed(d.id,c.user_id),'arrival_confirmed',true,'order',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'status',o.status,'preparation_status',o.preparation_status,'request_id',o.request_id,'receipt',jsonb_build_object('external_order_id',o.receipt->'external_order_id','provider_status',o.receipt->'provider_status','environment',o.receipt->'environment','provider_app_id',o.receipt->'provider_app_id','provider_shop_id',o.receipt->'provider_shop_id','provider_app_shop_id',o.receipt->'provider_app_shop_id','is_test',o.receipt->'is_test','test',o.receipt->'test','provider_sandbox',o.receipt->'provider_sandbox','logistics',o.receipt->'logistics')),'delivery',jsonb_build_object('id',d.id,'store_id',d.store_id,'order_id',d.order_id,'courier_id',d.courier_id,'source',d.source,'logistics_provider',d.logistics_provider,'status',d.status,'collected_at',d.collected_at,'arrived_at',d.arrived_at,'requires_delivery_code',d.requires_delivery_code,'delivery_code_verified_at',d.delivery_code_verified_at),'courier',jsonb_build_object('id',c.id,'store_id',c.store_id,'active',c.active,'fleet_type',c.fleet_type)) FROM public.deliveries d JOIN public.orders o ON o.id=d.order_id AND o.store_id=d.store_id JOIN public.couriers c ON c.id=d.courier_id WHERE d.id="+uid(delivery)+" AND c.user_id="+uid(actor)+" AND NOT (o.receipt?'marketplace_connection_id') AND pitacco_private.food99_prod_own_eligible(d.id,c.user_id,'verify_code',CASE WHEN o.receipt->'provider_status'='400'::jsonb THEN 400 WHEN o.receipt->'provider_status'='500'::jsonb THEN 500 ELSE NULL END) IS TRUE),'null'::jsonb)")

    def next_own_logistics(self):
        # Same persisted departure, ETA and GPS sources as the installed sandbox.
        # Never synthesize an ETA or dispatch on ready/400 alone.
        return self.query("SELECT coalesce((SELECT jsonb_build_object('delivery_id',d.id,'actor_id',c.user_id,'action',CASE WHEN o.receipt->'provider_status'='200'::jsonb THEN 'dispatch' ELSE 'track' END) FROM public.deliveries d JOIN public.orders o ON o.id=d.order_id AND o.store_id=d.store_id JOIN public.couriers c ON c.id=d.courier_id AND c.store_id=d.store_id LEFT JOIN public.courier_positions pos ON pos.courier_id=c.id WHERE d.store_id="+uid(APP_SHOP_ID)+" AND NOT (o.receipt?'marketplace_connection_id') AND d.deliver_by IS NOT NULL AND d.deliver_by>=d.collected_at AND d.deliver_by<=now()+interval '24 hours' AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.state IN ('reserved','acknowledged','uncertain','review')) AND ((pitacco_private.food99_prod_own_eligible(d.id,c.user_id,'dispatch',200) AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.action='dispatch')) OR (pitacco_private.food99_prod_own_eligible(d.id,c.user_id,'track',CASE WHEN o.receipt->'provider_status'='400'::jsonb THEN 400 WHEN o.receipt->'provider_status'='500'::jsonb THEN 500 ELSE NULL END) AND pos.observed_at BETWEEN now()-interval '60 seconds' AND now()+interval '5 seconds' AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.action='track' AND (j.reserved_at>=pos.observed_at OR j.reserved_at>now()-interval '15 seconds')))) ORDER BY CASE WHEN o.receipt->'provider_status'='200'::jsonb THEN 0 ELSE 1 END,d.updated_at,d.id LIMIT 1),'null'::jsonb)")

    def load_own_logistics(self,delivery,actor,action):
        if action not in ("dispatch","track"):raise ValueError("invalid_logistics_action")
        return self.query("SELECT coalesce((SELECT jsonb_build_object('authorized',true,'admitted',true,'custody_confirmed',true,'return_active',false,'departure_confirmed',true,'dispatch_confirmed',EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.delivery_id=d.id AND j.courier_id=d.courier_id AND j.action='dispatch' AND j.state='committed'), 'ready_after_departure',pitacco_private.food99_prod_ready_departed(d.id,c.user_id),'gps_courier_id',c.id,'limit_time',jsonb_build_object('pickup_time',floor(extract(epoch from d.collected_at))::bigint,'delivery_time',floor(extract(epoch from d.deliver_by))::bigint),'coordinate',jsonb_build_object('latitude',pos.latitude,'longitude',pos.longitude,'timestamp',floor(extract(epoch from pos.observed_at))::bigint),'order',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'status',o.status,'preparation_status',o.preparation_status,'request_id',o.request_id,'receipt',jsonb_build_object('external_order_id',o.receipt->'external_order_id','provider_status',o.receipt->'provider_status','environment',o.receipt->'environment','provider_app_id',o.receipt->'provider_app_id','provider_shop_id',o.receipt->'provider_shop_id','provider_app_shop_id',o.receipt->'provider_app_shop_id','is_test',o.receipt->'is_test','test',o.receipt->'test','provider_sandbox',o.receipt->'provider_sandbox','logistics',o.receipt->'logistics')),'delivery',jsonb_build_object('id',d.id,'store_id',d.store_id,'order_id',d.order_id,'courier_id',d.courier_id,'source',d.source,'logistics_provider',d.logistics_provider,'status',d.status,'collected_at',d.collected_at,'delivery_code_verified_at',d.delivery_code_verified_at),'courier',jsonb_build_object('id',c.id,'store_id',c.store_id,'active',c.active,'fleet_type',c.fleet_type,'name',c.name,'phone',c.phone)) FROM public.deliveries d JOIN public.orders o ON o.id=d.order_id AND o.store_id=d.store_id JOIN public.couriers c ON c.id=d.courier_id AND c.store_id=d.store_id LEFT JOIN public.courier_positions pos ON pos.courier_id=c.id WHERE d.id="+uid(delivery)+" AND c.user_id="+uid(actor)+" AND NOT (o.receipt?'marketplace_connection_id') AND d.deliver_by IS NOT NULL AND pitacco_private.food99_prod_own_eligible(d.id,c.user_id,'"+action+"',CASE WHEN o.receipt->'provider_status'='200'::jsonb THEN 200 WHEN o.receipt->'provider_status'='400'::jsonb THEN 400 WHEN o.receipt->'provider_status'='500'::jsonb THEN 500 ELSE NULL END) IS TRUE),'null'::jsonb)")

    def recover_own_code(self,delivery,actor):
        return self.query("SELECT coalesce((SELECT jsonb_build_object('id',j.id,'delivery_id',j.delivery_id,'actor_id',j.actor_id,'action',j.action,'state',j.state,'provider_errno',j.provider_errno,'external_order_id',a.provider_order_id,'proof_confirmed',d.status='entregue' AND pitacco_private.food99_prod_has_delivery_proof(d.id,d.store_id,o.id,d.courier_id,d.delivery_code_verified_at)) FROM pitacco_private.food99_production_own_journal j JOIN public.deliveries d ON d.id=j.delivery_id AND d.order_id=j.order_id AND d.store_id=j.store_id AND d.courier_id=j.courier_id JOIN public.orders o ON o.id=j.order_id AND o.store_id=j.store_id JOIN pitacco_private.food99_production_admissions a ON a.order_id=o.id AND a.store_id=o.store_id AND a.request_id=o.request_id AND a.provider_order_id=o.receipt->>'external_order_id' JOIN public.couriers c ON c.id=d.courier_id AND c.store_id=d.store_id JOIN auth.users u ON u.id=c.user_id WHERE j.delivery_id="+uid(delivery)+" AND j.actor_id="+uid(actor)+" AND NOT (o.receipt?'marketplace_connection_id') AND c.user_id=j.actor_id AND c.active AND c.fleet_type='propria' AND (u.banned_until IS NULL OR u.banned_until<=now()) AND j.action='verify_code' AND j.state<>'invalid_code' AND o.source='99food' AND o.receipt->>'environment'='production' AND o.receipt->'is_test'='false'::jsonb AND o.receipt->'test'='false'::jsonb AND o.receipt->'provider_sandbox'='false'::jsonb AND o.receipt->>'logistics'='loja' ORDER BY j.reserved_at DESC LIMIT 1),'null'::jsonb)")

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
        raw=json.dumps(receipt,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()
        if not 0<len(raw)<=1048576:raise ValueError("invalid_receipt")
        payload=base64.b64encode(raw).decode("ascii")
        # psql >=16 \bind sends values in the extended protocol, not SQL text.
        # All values have an independently validated safe alphabet; no shell
        # interpolation, no client-side literal substitution, no fallback.
        uid(store);uid(request)
        if not re.fullmatch("[A-Za-z0-9+/=]+",payload):raise ValueError("invalid_payload")
        # Check the policy in the SAME connection that submits the bound values.
        # Keep DDL logging and ordinary error reporting enabled.
        script=(
            "SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
            "\\gset\n\\if :safe\n"
            "SELECT pitacco_private.food99_production_admit($1::uuid,$2::uuid,$3::text,$4::bigint,convert_from(decode($5::text,'base64'),'UTF8')::jsonb)\n"
            "\\bind '"+store+"' '"+request+"' '"+digest+"' '"+str(timestamp)+"' '"+payload+"'\n"
            "\\g\n\\else\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\n"
        )
        result=self._execute(script,private_admission=True)
        if result=={"status":"logging_blocked"}:raise RuntimeError("database_payload_logging_not_safe")
        return result
    def admission_privacy_ready(self):
        # Synthetic, read-only probe on the identical connection profile.
        return self._execute("SELECT to_jsonb(("+ADMISSION_LOG_SAFE+"))\n",
                             private_admission=True) is True

    def admitted(self,order_id,request_id):
        from verify_event import exact_id
        oid=exact_id(order_id)
        return self.query("SELECT to_jsonb(exists(select 1 from pitacco_private.food99_production_admissions where store_id="+uid(APP_SHOP_ID)+" and provider_order_id='"+oid+"' and request_id="+uid(request_id)+"))")

    def resolve_order_scope(self,order,store):
        # Read-only trusted host resolution. Do not return a legacy fallback
        # when an enrolled secondary binding is missing or disabled.
        value=self.query("SELECT coalesce(pitacco_private.marketplace_99food_resolve_order_v2("+uid(order)+","+uid(store)+"),'null'::jsonb)")
        return None if value is None else ShopScope(**value)

    def resolve_delivery_scope(self,delivery,actor):
        value=self.query("SELECT coalesce(pitacco_private.marketplace_99food_resolve_delivery_v2("+uid(delivery)+","+uid(actor)+"),'null'::jsonb)")
        return None if value is None else ShopScope(**value)

class ScopedAdmissionDatabase:
    """Private, explicitly bound intake adapter for the #409 rehearsal.

    Deliberately does not expose the single-pilot action/own-logistics methods.
    Production host workers must not use it until all mutation lanes have been
    migrated and the per-connection operational rollout has been approved.
    """
    def __init__(self,scope,transport=None):
        if not isinstance(scope,ShopScope) or scope.connection_id is None:
            raise ValueError("explicit_connection_required")
        self.scope=scope
        self.transport=transport or Database()

    def admission_privacy_ready(self):
        return self.transport.admission_privacy_ready()

    def admission_enabled(self):
        s=self.scope
        return self.transport.query(
            "SELECT to_jsonb(pitacco_private.marketplace_99food_admission_ready_v2("
            +uid(s.connection_id)+","+uid(s.store_id)+"))")

    def admitted(self,order_id,request_id):
        from verify_event import exact_id
        from project_order import request_id as expected_request
        oid=exact_id(order_id)
        if request_id!=expected_request(oid,scope=self.scope):
            return False
        return self.transport.query(
            "SELECT to_jsonb(exists(select 1 from pitacco_private.food99_production_admissions a "
            "join pitacco_private.marketplace_order_identity_v2 x on x.order_id=a.order_id "
            "and x.store_id=a.store_id and x.external_order_id=a.provider_order_id "
            "where a.store_id="+uid(self.scope.store_id)+" and x.connection_id="+uid(self.scope.connection_id)
            +" and a.provider_order_id='"+oid+"' and a.request_id="+uid(request_id)+"))")

    def operational_enabled(self):
        s=self.scope
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_admission_ready_v2("+uid(s.connection_id)+","+uid(s.store_id)+") AND EXISTS(SELECT 1 FROM pitacco_private.marketplace_99food_runtime_v2 WHERE connection_id="+uid(s.connection_id)+" AND operational_admission_enabled))")

    def admit(self,store,request,digest,timestamp,receipt):
        return self._admit_scoped(store,request,digest,timestamp,receipt,operational=False)

    def admit_operational(self,store,request,digest,timestamp,receipt):
        return self._admit_scoped(store,request,digest,timestamp,receipt,operational=True)

    def _admit_scoped(self,store,request,digest,timestamp,receipt,*,operational):
        import base64
        from project_order import request_id as expected_request
        s=self.scope
        if store!=s.store_id or not isinstance(digest,str) or not re.fullmatch("[a-f0-9]{64}",digest):
            raise ValueError("invalid_scope")
        if type(timestamp) is not int or not 0<timestamp<=253402300799:
            raise ValueError("invalid_timestamp")
        if not isinstance(receipt,dict) or any(k in receipt for k in ("marketplace_identity","marketplace_connection_id")):
            raise ValueError("invalid_receipt")
        if (receipt.get("provider_app_id"),receipt.get("provider_app_shop_id"),receipt.get("provider_shop_id"))!=s.provider_identity:
            raise ValueError("receipt_scope")
        if request!=expected_request(receipt.get("external_order_id"),scope=s):
            raise ValueError("request_scope")
        if operational:
            # Stable descriptive amounts are not collection or settlement
            # authorization. The live-body overlay accepts the same bounded
            # amounts, keeps gross/fees NULL and blocks commission.
            import math
            receipt=dict(receipt)
            for key in ("subtotal","discount","total","delivery_fee_customer","delivery_fee_discount","provider_service_fee"):
                v=receipt.get(key)
                if v is not None and (type(v) not in (int,float) or not 0<=v<=10**10
                        or not math.isfinite(v) or not re.fullmatch(r"[0-9]{1,11}(?:\.[0-9]{1,2})?",str(v))):
                    raise ValueError("invalid_descriptive_amount")
            for key in ("provider_merchant_rule_basis","courier_collection","provider_operational_payment_verified"):
                if key in receipt:
                    if receipt[key] is not None:
                        raise ValueError("unexpected_financial_assertion")
                    del receipt[key]
            for key in ("payment","payment_online","payment_on_delivery","collect_on_delivery","amount_to_collect",
                        "provider_platform_payment_on_delivery","provider_platform_store_collection","change_for"):
                if receipt.get(key) is not None:
                    raise ValueError("unexpected_payment_assertion")
        raw=json.dumps(receipt,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()
        if not 0<len(raw)<=1048576:raise ValueError("invalid_receipt")
        payload=base64.b64encode(raw).decode("ascii")
        uid(s.connection_id);uid(store);uid(request)
        if not re.fullmatch("[A-Za-z0-9+/=]+",payload):raise ValueError("invalid_payload")
        script=(
            "SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
            "\\gset\n\\if :safe\n"
            "SELECT pitacco_private."+("marketplace_99food_admit_operational_v2" if operational else "marketplace_99food_admit_v2")+"($1::uuid,$2::uuid,$3::uuid,$4::text,$5::bigint,convert_from(decode($6::text,'base64'),'UTF8')::jsonb)\n"
            "\\bind '"+s.connection_id+"' '"+store+"' '"+request+"' '"+digest+"' '"+str(timestamp)+"' '"+payload+"'\n"
            "\\g\n\\else\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\n"
        )
        result=self.transport._execute(script,private_admission=True)
        if result=={"status":"logging_blocked"}:raise RuntimeError("database_payload_logging_not_safe")
        return result

class ScopedActionDatabase(ScopedAdmissionDatabase):
    """Bound preparation/cancellation adapter; never use legacy worker fallback."""
    def _scope_args(self):
        return uid(self.scope.connection_id)+","+uid(self.scope.store_id)

    def _action_args(self,id):
        return uid(id)+","+self._scope_args()

    def preflight(self):
        return self.transport.query("SELECT pitacco_private.marketplace_99food_action_preflight_v2("+self._scope_args()+")")

    def operational_lifecycle_identity(self,oid,rid):
        from project_order import request_id
        from verify_event import exact_id
        oid=exact_id(oid)
        if rid!=request_id(oid,scope=self.scope):raise ValueError("request_scope")
        return self.transport.query("""SELECT coalesce((SELECT jsonb_build_object('connection_id',f.connection_id,'store_id',f.store_id,
          'mode',o.receipt->>'logistics','number',o.receipt->>'display_number')
          FROM pitacco_private.marketplace_99food_operational_finance_v2 f
          JOIN pitacco_private.food99_production_admissions a ON a.order_id=f.order_id AND a.store_id=f.store_id
            AND a.request_id=f.request_id AND a.event_digest=f.event_digest AND a.provider_order_id=f.provider_order_id
          JOIN public.orders o ON o.id=f.order_id AND o.store_id=f.store_id AND o.request_id=f.request_id
          WHERE f.connection_id="""+uid(self.scope.connection_id)+""" AND f.store_id="""+uid(self.scope.store_id)+"""
          AND f.provider_order_id='"""+oid+"""' AND f.request_id="""+uid(rid)+"""
          AND o.source='99food' AND o.receipt->>'environment'='production'
          AND o.receipt->>'external_order_id'=f.provider_order_id
          AND o.receipt->'provider_operational_verified'='true'::jsonb
          AND o.receipt->'is_test'='false'::jsonb AND o.receipt->'test'='false'::jsonb AND o.receipt->'provider_sandbox'='false'::jsonb
          AND pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)), 'null'::jsonb)""")

    def external_stage_candidates(self):
        return self.transport.query("""SELECT coalesce(jsonb_agg(row_to_json(q)),'[]'::jsonb) FROM (
          SELECT a.provider_order_id AS oid,a.request_id AS rid,o.receipt->>'logistics' AS logistics,
            o.receipt->>'external_order_number' AS number
          FROM public.orders o
          JOIN pitacco_private.food99_production_admissions a ON a.order_id=o.id AND a.store_id=o.store_id AND a.request_id=o.request_id
          CROSS JOIN LATERAL pitacco_private.marketplace_99food_action_gate_v2(o.id) g
          WHERE o.store_id="""+uid(self.scope.store_id)+"""
          AND o.receipt->>'marketplace_connection_id'='"""+self.scope.connection_id+"""'
          AND pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'='"""+self.scope.connection_id+"""'
          AND o.created_at>=g.cutover_at AND o.created_at>=now()-interval '15 minutes'
          AND o.preparation_status='preparing'
          AND ((o.status='pending' AND o.receipt->'provider_status'='100'::jsonb AND o.receipt->>'logistics' IN ('loja','marketplace'))
          OR (o.status='accepted' AND o.receipt->'provider_status'='200'::jsonb AND o.receipt->>'logistics'='marketplace'
          AND EXISTS(SELECT 1 FROM pitacco_private.food99_production_actions j WHERE j.order_id=o.id AND j.action='ready' AND j.state='queued')))
          ORDER BY o.created_at DESC LIMIT 500
        ) q""")

    def reconcile_external_stage(self,oid,rid,status,observed):
        if type(status) is not int or status not in (200,400,500) or type(observed) is not int or not 0<observed<=253402300799:
            raise ValueError("external_stage_evidence")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_external_stage_v2("+self._request_args(oid,rid)+","+str(status)+","+str(observed)+"))")

    def acknowledged_preparation_candidates(self):
        return self.transport.query("""SELECT coalesce(jsonb_agg(row_to_json(q)),'[]'::jsonb) FROM (
          SELECT j.id,j.action,a.provider_order_id AS oid,a.request_id AS rid,
            o.receipt->>'logistics' AS logistics,o.receipt->>'external_order_number' AS number
          FROM pitacco_private.food99_production_actions j
          JOIN public.orders o ON o.id=j.order_id AND o.store_id=j.store_id
          JOIN pitacco_private.food99_production_admissions a ON a.order_id=o.id AND a.store_id=o.store_id AND a.request_id=o.request_id
          CROSS JOIN LATERAL pitacco_private.marketplace_99food_action_gate_v2(o.id) g
          WHERE j.state='acknowledged' AND j.provider_errno=0 AND j.acknowledged_at IS NOT NULL
          AND o.created_at>=g.cutover_at
          AND pitacco_private.marketplace_99food_action_bound_v2(j.id,"""+self._scope_args()+""")
          AND pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
          AND o.preparation_status='preparing'
          AND ((j.action='confirm' AND o.status='pending' AND o.receipt->'provider_status'='100'::jsonb)
           OR (j.action='ready' AND o.status='accepted' AND o.receipt->'provider_status'='200'::jsonb))
          ORDER BY j.acknowledged_at,j.id LIMIT 500
        ) q""")

    def _query_scoped_expression(self,expression):
        return self.transport.query("SELECT coalesce(to_jsonb("+expression+"),'null'::jsonb)")

    def next_action(self,exclude=()):
        if not isinstance(exclude,(tuple,list)) or len(exclude)>4:raise ValueError("invalid_exclusions")
        excluded=" AND q.id NOT IN ("+",".join(uid(x) for x in exclude)+")" if exclude else ""
        # Retain v4's retry ordering, retry timestamp and action filters.
        return self._query_scoped_expression("(SELECT jsonb_build_object('id',q.id,'action',q.action,'automatic',q.actor_id IS NULL,'reason_id',q.reason_id,'reason',q.reason,'local',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'request_id',o.request_id,'status',o.status,'preparation_status',o.preparation_status,'receipt',jsonb_build_object('external_order_id',o.receipt->'external_order_id','environment',o.receipt->'environment','provider_app_id',o.receipt->'provider_app_id','provider_shop_id',o.receipt->'provider_shop_id','provider_app_shop_id',o.receipt->'provider_app_shop_id','is_test',o.receipt->'is_test','test',o.receipt->'test','provider_sandbox',o.receipt->'provider_sandbox','logistics',o.receipt->'logistics','provider_status',o.receipt->'provider_status','marketplace_connection_id',o.receipt->'marketplace_connection_id'))) FROM pitacco_private.food99_production_actions q JOIN public.orders o ON o.id=q.order_id AND o.store_id=q.store_id WHERE q.store_id='"+self.scope.store_id+"'::uuid AND q.state='queued' AND q.action IN ('confirm','ready','cancel') AND (q.preflight_retry_at IS NULL OR q.preflight_retry_at<=clock_timestamp()) AND pitacco_private.marketplace_99food_action_can_send_v2(q.id,"+self._scope_args()+",false)"+excluded+" ORDER BY CASE WHEN q.action='confirm' THEN 0 ELSE 1 END,CASE WHEN q.preflight_retry_at IS NULL THEN 0 ELSE 1 END,q.created_at,q.id LIMIT 1)")
    def defer_preflight(self,id):
        uid(id)
        return self._query_scoped_expression("CASE WHEN pitacco_private.marketplace_99food_action_bound_v2('"+id+"'::uuid,"+self._scope_args()+") THEN pitacco_private.food99_defer_preflight('"+id+"'::uuid) ELSE false END") is True

    def enqueue_auto(self):
        return self.transport.query("SELECT coalesce(pitacco_private.marketplace_99food_enqueue_auto_v2("+self._scope_args()+"),'null'::jsonb)")

    def can_send(self,id,reserved):
        if type(reserved) is not bool:raise ValueError("invalid_phase")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_action_can_send_v2("+self._action_args(id)+","+str(reserved).lower()+"))")

    def reserve(self,id):
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_action_reserve_v2("+self._action_args(id)+"))")

    def record(self,id,state,errno):
        if state not in ("acknowledged","uncertain","review") or (state=="acknowledged" and (type(errno) is not int or errno!=0)) or (state!="acknowledged" and errno is not None):
            raise ValueError("invalid_record")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_action_record_v2("+self._action_args(id)+",'"+state+"',"+("NULL" if errno is None else "0")+"))")

    def commit(self,id,status):
        if type(status) is not int or status not in (200,400,500):raise ValueError("invalid_status")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_action_commit_v2("+self._action_args(id)+","+str(status)+"))")

    def reconcile_cancel(self,oid,request,status,observed):
        from verify_event import exact_id
        from project_order import CANCELLED,request_id
        oid=exact_id(oid)
        if request!=request_id(oid,scope=self.scope):raise ValueError("request_scope")
        if type(status) is not int or status not in CANCELLED or type(observed) is not int or not 0<observed<=253402300799:
            raise ValueError("invalid_cancel_evidence")
        return self.transport.query("SELECT pitacco_private.marketplace_99food_reconcile_cancel_v2("+self._scope_args()+",'"+oid+"',"+uid(request)+","+str(status)+","+str(observed)+")")

class ScopedOperationsDatabase(ScopedActionDatabase):
    """Account-bound worker lanes, preserving the existing order-level journals."""
    def _request_args(self,oid,request):
        from verify_event import exact_id
        from project_order import request_id
        oid=exact_id(oid)
        if request!=request_id(oid,scope=self.scope):raise ValueError("request_scope")
        return self._scope_args()+",'"+oid+"',"+uid(request)

    def claim_finance(self,lane):
        if lane not in ("payment","reconciliation"):
            raise ValueError("invalid_finance_lane")
        return self.transport.query("SELECT pitacco_private.marketplace_99food_claim_finance_v2("+self._scope_args()+",'"+lane+"')")

    def submit_finance(self,lane,evidence):
        """Only the independently verified provider evidence can be submitted.
        No arbitrary SQL or provider mutation; no fallback to a legacy account.
        """
        import base64
        from project_order import request_id
        from verify_event import exact_id
        names={"payment":"marketplace_99food_verify_operational_payment_v2",
               "reconciliation":"marketplace_99food_finalize_completed_finance_v2"}
        if lane not in names or not isinstance(evidence,dict):
            raise ValueError("invalid_finance_evidence")
        if evidence.get("store_id")!=self.scope.store_id:
            raise ValueError("finance_store_scope")
        oid=exact_id(evidence.get("provider_order_id"))
        if evidence.get("request_id")!=request_id(oid,scope=self.scope):
            raise ValueError("finance_request_scope")
        if not isinstance(evidence.get("event_digest"),str) or not re.fullmatch("[a-f0-9]{64}",evidence["event_digest"]):
            raise ValueError("finance_digest")
        raw=json.dumps(evidence,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()
        if not 0<len(raw)<=65536:
            raise ValueError("finance_evidence_size")
        payload=base64.b64encode(raw).decode("ascii")
        script=("SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
                "\\gset\n\\if :safe\n"
                "SELECT pitacco_private."+names[lane]+"($1::uuid,$2::uuid,convert_from(decode($3::text,'base64'),'UTF8')::jsonb)\n"
                "\\bind '"+self.scope.connection_id+"' '"+self.scope.store_id+"' '"+payload+"'\n"
                "\\g\n\\else\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\n")
        result=self.transport._execute(script,private_admission=True)
        if result=={"status":"logging_blocked"}:
            raise RuntimeError("database_payload_logging_not_safe")
        return result

    def partner_enabled(self):
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_partner_enabled_v2("+self._scope_args()+"))")

    def reconcile_native_accept(self,oid,request,status,observed):
        if type(status) is not int or status not in (200,400,500):
            raise ValueError("invalid_native_accept_status")
        if type(observed) is not int or not 0<observed<=253402300799:
            raise ValueError("invalid_native_accept_timestamp")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_reconcile_native_accept_v2("+self._request_args(oid,request)+","+str(status)+","+str(observed)+"))")

    def complete_native(self,oid,request,event,observed):
        if any(type(x) is not int or not 0<x<=253402300799 for x in (event,observed)):
            raise ValueError("invalid_native_completion_timestamp")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_complete_native_v2("+self._request_args(oid,request)+","+str(event)+","+str(observed)+"))")

    def record_partner(self,oid,request,event,delivery,status,observed):
        from project_order import CANCELLED
        from partner_logistics import STATES
        if any(type(x) is not int or not 0<x<=253402300799 for x in (event,observed)):
            raise ValueError("invalid_partner_timestamp")
        if type(delivery) is not int or delivery not in STATES or type(status) is not int or status not in CANCELLED | {100,200,400,500,600}:
            raise ValueError("invalid_partner_status")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_record_partner_v2("+self._request_args(oid,request)+","+str(event)+","+str(delivery)+","+str(status)+","+str(observed)+"))")

    def record_rider(self,oid,request,event,delivery,status,observed,name,phone):
        # Contact fields use the same privacy-protected bound transport as
        # admission. Never interpolate them into SQL or normal logs.
        import base64
        from verify_event import exact_id
        from partner_logistics import STATES
        from project_order import CANCELLED
        oid=exact_id(oid);uid(request)
        from project_order import request_id
        if request!=request_id(oid,scope=self.scope):raise ValueError('request_scope')
        if any(type(x) is not int or not 0<x<=253402300799 for x in (event,observed)):
            raise ValueError("invalid_rider_timestamp")
        if type(delivery) is not int or delivery not in STATES or type(status) is not int or status not in CANCELLED | {100,200,400,500,600}:
            raise ValueError("invalid_rider_status")
        if any(x is not None and not isinstance(x,str) for x in (name,phone)):
            raise ValueError("invalid_contact")
        raw=json.dumps({"name":name,"phone":phone},ensure_ascii=False,separators=(",",":")).encode()
        if len(raw)>2048:raise ValueError("invalid_contact_length")
        payload=base64.b64encode(raw).decode("ascii")
        script=("SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
                "\\gset\n\\if :safe\n"
                "SELECT to_jsonb(pitacco_private.marketplace_99food_record_rider_v2($1::uuid,$2::uuid,$3::text,$4::uuid,$5::bigint,$6::integer,$7::integer,$8::bigint,(convert_from(decode($9::text,'base64'),'UTF8')::jsonb)->>'name',(convert_from(decode($9::text,'base64'),'UTF8')::jsonb)->>'phone'))\n"
                "\\bind '"+self.scope.connection_id+"' '"+self.scope.store_id+"' '"+oid+"' '"+request+"' '"+str(event)+"' '"+str(delivery)+"' '"+str(status)+"' '"+str(observed)+"' '"+payload+"'\n"
                "\\g\n\\else\nSELECT to_jsonb('logging_blocked'::text);\n\\endif\n")
        result=self.transport._execute(script,private_admission=True)
        if result=="logging_blocked":raise RuntimeError("database_payload_logging_not_safe")
        return result


    def native_candidates(self):
        return self.transport.query("SELECT coalesce(jsonb_agg(row_to_json(q)),'[]'::jsonb) FROM (SELECT a.provider_order_id AS oid,a.request_id AS rid,o.receipt->>'external_order_number' AS number FROM pitacco_private.food99_production_admissions a JOIN public.orders o ON o.id=a.order_id AND o.store_id=a.store_id AND o.request_id=a.request_id CROSS JOIN LATERAL pitacco_private.marketplace_99food_partner_gate_v2(o.id) p WHERE a.store_id="+uid(self.scope.store_id)+" AND o.receipt->>'marketplace_connection_id'="+uid(self.scope.connection_id)+"::text AND o.created_at>=p.cutover_at AND o.source='99food' AND o.status IN ('pending','accepted') AND o.preparation_status IS DISTINCT FROM 'completed' AND o.receipt->>'logistics'='marketplace' AND o.receipt->'provider_status' IN ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb) ORDER BY o.created_at,a.provider_order_id LIMIT 500) q")

    def _own_scope(self,delivery,actor):
        return uid(delivery)+","+uid(actor)+","+self._scope_args()

    def _journal(self,reservation):
        return uid(reservation)+","+self._scope_args()

    def reserve_own(self,delivery,actor,action,expected):
        Database._own_args(delivery,actor,action,expected)
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_own_reserve_v2("+self._own_scope(delivery,actor)+",'"+action+"',"+str(expected)+"))")

    def can_send_own(self,reservation,delivery,actor,action,expected):
        Database._own_args(delivery,actor,action,expected)
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_own_can_send_v2("+uid(reservation)+","+self._own_scope(delivery,actor)+",'"+action+"',"+str(expected)+"))")

    def record_own(self,reservation,state,errno):
        if state not in ("acknowledged","uncertain","review") or (state=="acknowledged" and (type(errno) is not int or errno!=0)) or (state!="acknowledged" and errno is not None):
            raise ValueError("invalid_own_record")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_own_record_v2("+self._journal(reservation)+",'"+state+"',"+("NULL" if errno is None else "0")+"))")

    def reject_own_code(self,reservation,status,errno):
        if type(status) is not int or status not in (400,500) or type(errno) is not int or errno!=12040:raise ValueError("invalid_own_rejection")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_own_reject_v2("+self._journal(reservation)+","+str(status)+",12040))")

    def commit_own_track(self,reservation):
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_own_track_v2("+self._journal(reservation)+"))")

    def _commit_own(self,reservation,delivery,actor,status,observed,code):
        if type(status) is not int or status not in ((600,) if code else (400,500)) or type(observed) is not int or not 0<observed<=253402300799:
            raise ValueError("invalid_own_evidence")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_own_commit_v2("+uid(reservation)+","+self._own_scope(delivery,actor)+","+str(status)+","+str(observed)+","+str(code).lower()+"))")

    def commit_own_dispatch(self,reservation,delivery,actor,status,observed):
        return self._commit_own(reservation,delivery,actor,status,observed,False)

    def commit_own_code(self,reservation,delivery,actor,status,observed):
        return self._commit_own(reservation,delivery,actor,status,observed,True)

    def next_own_logistics(self):
        # Same persisted departure, ETA and GPS sources as the installed sandbox.
        # Never synthesize an ETA or dispatch on ready/400 alone.
        return self.transport.query("SELECT coalesce((SELECT jsonb_build_object('delivery_id',d.id,'actor_id',c.user_id,'action',CASE WHEN o.receipt->'provider_status'='200'::jsonb THEN 'dispatch' ELSE 'track' END) FROM public.deliveries d JOIN public.orders o ON o.id=d.order_id AND o.store_id=d.store_id JOIN public.couriers c ON c.id=d.courier_id AND c.store_id=d.store_id LEFT JOIN public.courier_positions pos ON pos.courier_id=c.id WHERE d.store_id="+uid(self.scope.store_id)+" AND d.store_id="+uid(self.scope.store_id)+" AND o.receipt->>'marketplace_connection_id'="+uid(self.scope.connection_id)+"::text AND pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id) AND d.deliver_by IS NOT NULL AND d.deliver_by>=d.collected_at AND d.deliver_by<=now()+interval '24 hours' AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.state IN ('reserved','acknowledged','uncertain','review')) AND ((pitacco_private.food99_prod_own_eligible(d.id,c.user_id,'dispatch',200) AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.action='dispatch')) OR (pitacco_private.food99_prod_own_eligible(d.id,c.user_id,'track',CASE WHEN o.receipt->'provider_status'='400'::jsonb THEN 400 WHEN o.receipt->'provider_status'='500'::jsonb THEN 500 ELSE NULL END) AND pos.observed_at BETWEEN now()-interval '60 seconds' AND now()+interval '5 seconds' AND NOT EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.action='track' AND (j.reserved_at>=pos.observed_at OR j.reserved_at>now()-interval '15 seconds')))) ORDER BY CASE WHEN o.receipt->'provider_status'='200'::jsonb THEN 0 ELSE 1 END,d.updated_at,d.id LIMIT 1),'null'::jsonb)")


    def load_own_logistics(self,delivery,actor,action):
        if action not in ("dispatch","track"):raise ValueError("invalid_logistics_action")
        return self.transport.query("SELECT coalesce((SELECT jsonb_build_object('authorized',true,'admitted',true,'custody_confirmed',true,'return_active',false,'departure_confirmed',true,'dispatch_confirmed',EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.delivery_id=d.id AND j.courier_id=d.courier_id AND j.action='dispatch' AND j.state='committed'), 'ready_after_departure',pitacco_private.food99_prod_ready_departed(d.id,c.user_id),'gps_courier_id',c.id,'limit_time',jsonb_build_object('pickup_time',floor(extract(epoch from d.collected_at))::bigint,'delivery_time',floor(extract(epoch from d.deliver_by))::bigint),'coordinate',jsonb_build_object('latitude',pos.latitude,'longitude',pos.longitude,'timestamp',floor(extract(epoch from pos.observed_at))::bigint),'order',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'status',o.status,'preparation_status',o.preparation_status,'request_id',o.request_id,'receipt',jsonb_build_object('external_order_id',o.receipt->'external_order_id','marketplace_connection_id',o.receipt->'marketplace_connection_id','provider_status',o.receipt->'provider_status','environment',o.receipt->'environment','provider_app_id',o.receipt->'provider_app_id','provider_shop_id',o.receipt->'provider_shop_id','provider_app_shop_id',o.receipt->'provider_app_shop_id','is_test',o.receipt->'is_test','test',o.receipt->'test','provider_sandbox',o.receipt->'provider_sandbox','logistics',o.receipt->'logistics')),'delivery',jsonb_build_object('id',d.id,'store_id',d.store_id,'order_id',d.order_id,'courier_id',d.courier_id,'source',d.source,'logistics_provider',d.logistics_provider,'status',d.status,'collected_at',d.collected_at,'delivery_code_verified_at',d.delivery_code_verified_at),'courier',jsonb_build_object('id',c.id,'store_id',c.store_id,'active',c.active,'fleet_type',c.fleet_type,'name',c.name,'phone',c.phone)) FROM public.deliveries d JOIN public.orders o ON o.id=d.order_id AND o.store_id=d.store_id JOIN public.couriers c ON c.id=d.courier_id AND c.store_id=d.store_id LEFT JOIN public.courier_positions pos ON pos.courier_id=c.id WHERE d.id="+uid(delivery)+" AND c.user_id="+uid(actor)+" AND d.store_id="+uid(self.scope.store_id)+" AND o.receipt->>'marketplace_connection_id'="+uid(self.scope.connection_id)+"::text AND pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id) AND d.deliver_by IS NOT NULL AND pitacco_private.food99_prod_own_eligible(d.id,c.user_id,'"+action+"',CASE WHEN o.receipt->'provider_status'='200'::jsonb THEN 200 WHEN o.receipt->'provider_status'='400'::jsonb THEN 400 WHEN o.receipt->'provider_status'='500'::jsonb THEN 500 ELSE NULL END) IS TRUE),'null'::jsonb)")


    def load_own_code(self,delivery,actor):
        # Host only. No customer address, PIN, courier phone or raw payload.
        return self.transport.query("SELECT coalesce((SELECT jsonb_build_object('authorized',true,'admitted',true,'custody_confirmed',true,'return_active',false,'dispatch_confirmed',EXISTS(SELECT 1 FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.delivery_id=d.id AND j.courier_id=d.courier_id AND j.action='dispatch' AND j.state='committed'), 'ready_after_departure',pitacco_private.food99_prod_ready_departed(d.id,c.user_id),'arrival_confirmed',true,'order',jsonb_build_object('id',o.id,'store_id',o.store_id,'source',o.source,'status',o.status,'preparation_status',o.preparation_status,'request_id',o.request_id,'receipt',jsonb_build_object('external_order_id',o.receipt->'external_order_id','marketplace_connection_id',o.receipt->'marketplace_connection_id','provider_status',o.receipt->'provider_status','environment',o.receipt->'environment','provider_app_id',o.receipt->'provider_app_id','provider_shop_id',o.receipt->'provider_shop_id','provider_app_shop_id',o.receipt->'provider_app_shop_id','is_test',o.receipt->'is_test','test',o.receipt->'test','provider_sandbox',o.receipt->'provider_sandbox','logistics',o.receipt->'logistics')),'delivery',jsonb_build_object('id',d.id,'store_id',d.store_id,'order_id',d.order_id,'courier_id',d.courier_id,'source',d.source,'logistics_provider',d.logistics_provider,'status',d.status,'collected_at',d.collected_at,'arrived_at',d.arrived_at,'requires_delivery_code',d.requires_delivery_code,'delivery_code_verified_at',d.delivery_code_verified_at),'courier',jsonb_build_object('id',c.id,'store_id',c.store_id,'active',c.active,'fleet_type',c.fleet_type)) FROM public.deliveries d JOIN public.orders o ON o.id=d.order_id AND o.store_id=d.store_id JOIN public.couriers c ON c.id=d.courier_id WHERE d.id="+uid(delivery)+" AND c.user_id="+uid(actor)+" AND d.store_id="+uid(self.scope.store_id)+" AND o.receipt->>'marketplace_connection_id'="+uid(self.scope.connection_id)+"::text AND pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id) AND pitacco_private.food99_prod_own_eligible(d.id,c.user_id,'verify_code',CASE WHEN o.receipt->'provider_status'='400'::jsonb THEN 400 WHEN o.receipt->'provider_status'='500'::jsonb THEN 500 ELSE NULL END) IS TRUE),'null'::jsonb)")


    def external_completion_candidates(self):
        # Official evidence can close a locally active delivery without
        # inventing a PIN or recording a payment. Match v4's own-fleet
        # eligibility and leave any physical return to its own workflow.
        return self.transport.query("""SELECT coalesce(jsonb_agg(row_to_json(q)),'[]'::jsonb) FROM (
          SELECT a.provider_order_id AS oid,a.request_id AS rid,d.id AS delivery_id,
            o.receipt->>'external_order_number' AS number
          FROM public.deliveries d
          JOIN public.orders o ON o.id=d.order_id AND o.store_id=d.store_id
          JOIN pitacco_private.food99_production_admissions a ON a.order_id=o.id AND a.store_id=o.store_id
            AND a.request_id=o.request_id AND a.provider_order_id=o.receipt->>'external_order_id'
          WHERE o.store_id="""+uid(self.scope.store_id)+"""
          AND o.receipt->>'marketplace_connection_id'="""+uid(self.scope.connection_id)+"""::text
          AND pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
          AND pitacco_private.marketplace_99food_resolve_order_v2(o.id,o.store_id)->>'connection_id'="""+uid(self.scope.connection_id)+"""::text
          AND o.source='99food' AND o.status='accepted' AND o.preparation_status IN ('ready','completed')
          AND o.receipt->>'environment'='production' AND o.receipt->>'logistics'='loja'
          AND o.receipt->'is_test'='false'::jsonb AND o.receipt->'test'='false'::jsonb AND o.receipt->'provider_sandbox'='false'::jsonb
          AND d.source='99food' AND d.logistics_provider='loja'
          AND ((d.status='retirada' AND d.collected_at IS NOT NULL AND d.courier_id IS NOT NULL
            AND EXISTS(SELECT 1 FROM public.couriers c WHERE c.id=d.courier_id AND c.store_id=o.store_id AND c.fleet_type='propria'))
            OR (d.status='pendente' AND d.courier_id IS NULL AND d.collected_at IS NULL AND d.batch_id IS NULL
            AND d.created_at<now()-interval '2 minutes'))
          AND NOT EXISTS(SELECT 1 FROM pitacco_private.own_delivery_returns r WHERE r.delivery_id=d.id)
          ORDER BY d.created_at,d.id LIMIT 500
        ) q""")

    def reconcile_external_completion(self,delivery,oid,rid,status,observed):
        from verify_event import exact_id
        from project_order import request_id
        oid=exact_id(oid)
        if rid!=request_id(oid,scope=self.scope) or type(status) is not int or status!=600 or type(observed) is not int or not 0<observed<=253402300799:
            raise ValueError("external_completion_evidence")
        return self.transport.query("SELECT to_jsonb(pitacco_private.marketplace_99food_reconcile_external_completion_v2("
            +self._scope_args()+","+uid(delivery)+",'"+oid+"',600,"+str(observed)+"))")

    def acknowledged_own_candidates(self):
        # Only already acknowledged PINs; no uncertain send or external
        # completion may bypass local custody/payment checks.
        return self.transport.query("""SELECT coalesce(jsonb_agg(row_to_json(q)),'[]'::jsonb) FROM (
          SELECT a.provider_order_id AS oid,d.id AS delivery_id,j.actor_id
          FROM pitacco_private.food99_production_own_journal j
          JOIN public.deliveries d ON d.id=j.delivery_id AND d.order_id=j.order_id AND d.store_id=j.store_id AND d.courier_id=j.courier_id
          JOIN public.orders o ON o.id=j.order_id AND o.store_id=j.store_id
          JOIN pitacco_private.food99_production_admissions a ON a.order_id=o.id AND a.store_id=o.store_id AND a.request_id=o.request_id AND a.provider_order_id=o.receipt->>'external_order_id'
          JOIN public.couriers c ON c.id=d.courier_id AND c.store_id=d.store_id AND c.user_id=j.actor_id
          JOIN auth.users u ON u.id=c.user_id
          WHERE j.action='verify_code' AND j.state='acknowledged' AND j.provider_errno=0 AND j.acknowledged_at IS NOT NULL
          AND d.status='retirada' AND d.collected_at IS NOT NULL AND d.arrived_at IS NOT NULL AND d.requires_delivery_code AND d.delivery_code_verified_at IS NULL
          AND o.source='99food' AND o.status='accepted' AND o.preparation_status='ready' AND o.receipt->>'logistics'='loja'
          AND o.receipt->>'environment'='production' AND o.receipt->'is_test'='false'::jsonb AND o.receipt->'test'='false'::jsonb AND o.receipt->'provider_sandbox'='false'::jsonb
          AND c.active AND c.fleet_type='propria' AND (u.banned_until IS NULL OR u.banned_until<=now())
          AND o.store_id="""+uid(self.scope.store_id)+""" AND o.receipt->>'marketplace_connection_id'="""+uid(self.scope.connection_id)+"""::text
          AND pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
          AND pitacco_private.marketplace_99food_payment_ready_v2(o.receipt,o.gross,d.courier_id)
          AND NOT EXISTS(SELECT 1 FROM pitacco_private.own_delivery_returns r WHERE r.delivery_id=d.id)
          ORDER BY j.acknowledged_at,j.id LIMIT 500
        ) q""")

    def recover_own_code(self,delivery,actor):
        return self.transport.query("SELECT coalesce((SELECT jsonb_build_object('id',j.id,'delivery_id',j.delivery_id,'actor_id',j.actor_id,'action',j.action,'state',j.state,'provider_errno',j.provider_errno,'external_order_id',a.provider_order_id,'store_id',o.store_id,'connection_id',o.receipt->>'marketplace_connection_id','proof_confirmed',d.status='entregue' AND pitacco_private.food99_prod_has_delivery_proof(d.id,d.store_id,o.id,d.courier_id,d.delivery_code_verified_at)) FROM pitacco_private.food99_production_own_journal j JOIN public.deliveries d ON d.id=j.delivery_id AND d.order_id=j.order_id AND d.store_id=j.store_id AND d.courier_id=j.courier_id JOIN public.orders o ON o.id=j.order_id AND o.store_id=j.store_id JOIN pitacco_private.food99_production_admissions a ON a.order_id=o.id AND a.store_id=o.store_id AND a.request_id=o.request_id AND a.provider_order_id=o.receipt->>'external_order_id' JOIN public.couriers c ON c.id=d.courier_id AND c.store_id=d.store_id JOIN auth.users u ON u.id=c.user_id WHERE j.delivery_id="+uid(delivery)+" AND j.actor_id="+uid(actor)+" AND d.store_id="+uid(self.scope.store_id)+" AND o.receipt->>'marketplace_connection_id'="+uid(self.scope.connection_id)+"::text AND pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id) AND c.user_id=j.actor_id AND c.active AND c.fleet_type='propria' AND (u.banned_until IS NULL OR u.banned_until<=now()) AND j.action='verify_code' AND j.state<>'invalid_code' AND o.source='99food' AND o.receipt->>'environment'='production' AND o.receipt->'is_test'='false'::jsonb AND o.receipt->'test'='false'::jsonb AND o.receipt->'provider_sandbox'='false'::jsonb AND o.receipt->>'logistics'='loja' ORDER BY j.reserved_at DESC LIMIT 1),'null'::jsonb)")

