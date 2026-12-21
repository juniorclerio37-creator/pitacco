"""Narrow lifecycle projection for a journal-bound independent admission.

The caller must explicitly authorize the fallback using the private admission
journal. The normal strict projector remains unchanged for all other orders.
Do not use this projection for finance, settlement, collection or admission.
"""
from project_order import project, CANCELLED, request_id
from operational_admission import operational_detail
from verify_event import exact_id

def lifecycle_projection(response,oid,*,independent=False):
    try:return project(response,oid)
    except ValueError:
        if independent is not True:raise
    op=operational_detail(response,oid)
    if op["status"] not in (100,200,400,500,600) and op["status"] not in CANCELLED:
        raise ValueError("unknown_status")
    if op["mode"] not in ("own","platform"):raise ValueError("unsupported_lifecycle_mode")
    return {"environment":"production","order_id":exact_id(oid),
      "order_index":op["order_index"],"request_id":request_id(oid),
      "provider_status":op["status"],"terminal":op["status"]==600 or op["status"] in CANCELLED,
      "mode":op["mode"],"logistics":"loja" if op["mode"]=="own" else "marketplace",
      "review":["accounting_unreconciled"],"operational_write_allowed":False}

def project_admitted_lifecycle(response,oid,*,database=None):
    """Strict first; only a matching private journal permits sparse lifecycle data."""
    try:return project(response,oid)
    except ValueError:
        pass
    oid=exact_id(oid)
    if database is None:
        from database_adapter import Database
        database=Database()
    from database_adapter import uid
    from verify_event import APP_SHOP_ID
    candidate=lifecycle_projection(response,oid,independent=True)
    # Check identity against persisted operational admission, not arbitrary flags
    # supplied by a request or webhook. No customer or financial data selected.
    if database.query("SELECT to_jsonb(to_regclass('pitacco_private.food99_operational_finance') IS NOT NULL)") is not True:
        raise ValueError("independent_admission_not_installed")
    scope=database.query("SELECT coalesce((SELECT jsonb_build_object('mode',o.receipt->>'logistics','number',o.receipt->>'display_number') FROM pitacco_private.food99_operational_finance f JOIN pitacco_private.food99_production_admissions a ON a.order_id=f.order_id AND a.store_id=f.store_id AND a.request_id=f.request_id AND a.event_digest=f.event_digest AND a.provider_order_id=f.provider_order_id JOIN public.orders o ON o.id=f.order_id AND o.store_id=f.store_id AND o.request_id=f.request_id WHERE f.store_id="+uid(APP_SHOP_ID)+" AND f.provider_order_id='"+oid+"' AND f.request_id="+uid(request_id(oid))+" AND o.source='99food' AND o.receipt->>'environment'='production' AND o.receipt->>'external_order_id'=f.provider_order_id AND o.receipt->'provider_operational_verified'='true'::jsonb AND o.receipt->'is_test'='false'::jsonb AND o.receipt->'test'='false'::jsonb AND o.receipt->'provider_sandbox'='false'::jsonb),'null'::jsonb)")
    if not isinstance(scope,dict) or scope.get("mode")!=candidate["logistics"] or scope.get("number")!=str(candidate["order_index"]):
        raise ValueError("independent_admission_scope")
    return candidate
