"""Bounded automatic recovery for already admitted native marketplace orders.

Read official detail; use only original, authenticated delivery evidence for
physical progress. No provider POST, no admission, no courier creation.
"""
import time
from plan_event import plan_event
from partner_reconciliation import persist_rider
from project_order import project, request_id, CANCELLED
from verify_event import APP_SHOP_ID, decode_event, exact_id, reject_test_marker
from shop_scope import LEGACY_SCOPE

RECOVERY_INTERVAL=60
MAX_CANDIDATES=500

def candidates(db):
    return db.query("""SELECT coalesce(jsonb_agg(row_to_json(q)),'[]'::jsonb) FROM (
      SELECT a.provider_order_id AS oid,a.request_id AS rid,
      o.receipt->>'external_order_number' AS number
      FROM pitacco_private.food99_production_admissions a
      JOIN public.orders o ON o.id=a.order_id AND o.store_id=a.store_id AND o.request_id=a.request_id
      JOIN pitacco_private.food99_production_pilot p ON p.store_id=a.store_id
      WHERE p.enabled AND p.partner_status_enabled
      AND a.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
      AND NOT (o.receipt?'marketplace_connection_id')
      AND o.created_at>=p.cutover_at AND o.source='99food'
      AND o.status IN ('pending','accepted') AND o.preparation_status IS DISTINCT FROM 'completed'
      AND o.receipt->>'environment'='production' AND o.receipt->>'logistics'='marketplace'
      AND o.receipt->>'external_order_id'=a.provider_order_id
      AND o.receipt->'is_test'='false'::jsonb AND o.receipt->'test'='false'::jsonb
      AND o.receipt->'provider_sandbox'='false'::jsonb
      AND o.receipt->'provider_status' IN ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
      ORDER BY o.created_at,a.provider_order_id LIMIT 500
    ) q""")

def recover(inbox,db,reader,*,clock=time.time,scope=LEGACY_SCOPE):
    if any(getattr(x,'scope',LEGACY_SCOPE)!=scope for x in (inbox,db,reader)):
        raise ValueError('adapter_scope')
    if db.partner_enabled() is not True:
        return {"status":"disabled"}
    # Secondary adapters must provide a query constrained by the immutable connection.
    rows=candidates(db) if scope==LEGACY_SCOPE else db.native_candidates()
    row=inbox.reserve_native_recovery(rows,int(clock()),RECOVERY_INTERVAL)
    if row is None:
        return {"status":"empty"}
    oid=exact_id(row["oid"]);rid=row["rid"]
    if rid!=request_id(oid,scope=scope) or db.admitted(oid,rid) is not True:
        return {"status":"review"}
    logistics=inbox.original_native_event(oid,"deliveryStatus")
    # New is sufficient to trigger a fresh terminal read, not to prove pickup.
    trigger=logistics or inbox.original_native_event(oid,"orderFinish") or inbox.original_native_event(oid,"orderNew")
    if trigger is None:
        return {"status":"no_evidence"}
    event=decode_event(trigger["payload"])
    reject_test_marker(event);reject_test_marker(event["data"])
    ts=trigger["provider_timestamp"]
    if type(ts) is not int or ts<=0 or event.get("timestamp")!=ts or exact_id(trigger["order_id"])!=oid:
        return {"status":"review"}
    started=clock()
    plan=plan_event(trigger,reader,scope=scope)
    observed=clock()
    if not 0<=observed-started<=25:
        return {"status":"deferred"}
    p=plan["projection"]
    if p["mode"]!="platform" or str(p["order_index"])!=row["number"]:
        return {"status":"review"}
    status=p["provider_status"]
    if status==600:
        return {"status":db.complete_native(oid,rid,ts,int(observed))}
    if status in CANCELLED:
        result=db.reconcile_cancel(oid,rid,status,int(observed))
        return {"status":result["status"]}
    if logistics is None:
        # Secondary marketplace orders may have been accepted in the provider
        # portal without a delivery event. Recover only preparation, never
        # courier pickup or custody. Two fresh scoped details must agree.
        if scope!=LEGACY_SCOPE and status in (200,400,500):
            fresh=project(reader.detail(oid),oid,scope=scope)
            verified=clock()
            if not 0<=verified-started<=25 or fresh["mode"]!="platform" or fresh["provider_status"]!=status or str(fresh["order_index"])!=row["number"]:
                return {"status":"review"}
            result=db.reconcile_native_accept(oid,rid,status,int(verified))
            if result not in ("advance","duplicate","review","not_admitted","disabled"):
                raise ValueError("native_accept_unconfirmed")
            return {"status":result}
        return {"status":"no_delivery_evidence"}
    partner=plan["partner_logistics"]
    if partner is None:
        return {"status":"review"}
    result=db.record_partner(oid,rid,ts,partner["provider_delivery_status"],status,int(observed))
    if result in ("advance","duplicate","stale"):
        persist_rider(db,oid,rid,ts,partner,int(observed),event)
    return {"status":result}
