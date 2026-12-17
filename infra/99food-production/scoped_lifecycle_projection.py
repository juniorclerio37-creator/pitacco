"""Scoped equivalent of deployed v4 lifecycle projection.

Strict projector remains the default. Only an exact durable operational
admission authorizes the reduced projection; never use for payment or totals.
"""
from project_order import project, request_id, CANCELLED
from scoped_payment_evidence import operational_detail
from shop_scope import LEGACY_SCOPE
from verify_event import exact_id

def project_admitted_lifecycle(response,oid,*,scope,lookup):
    try:
        return project(response,oid,scope=scope)
    except ValueError:
        if scope==LEGACY_SCOPE:raise
    oid=exact_id(oid)
    op=operational_detail(response,oid,scope)
    status=op["status"];mode=op["mode"]
    if mode not in ("own","platform") or (status not in (100,200,400,500,600) and status not in CANCELLED):
        raise ValueError("lifecycle_state")
    rid=request_id(oid,scope=scope)
    logistics="loja" if mode=="own" else "marketplace"
    binding=lookup(oid,rid)
    if not isinstance(binding,dict) or binding.get("connection_id")!=scope.connection_id or binding.get("store_id")!=scope.store_id or binding.get("mode")!=logistics or binding.get("number")!=str(op["order_index"]):
        raise ValueError("independent_admission_scope")
    return {"environment":"production","order_id":oid,"order_index":op["order_index"],
            "request_id":rid,"provider_status":status,"terminal":status==600 or status in CANCELLED,
            "mode":mode,"logistics":logistics,"review":["accounting_unreconciled"],
            "operational_write_allowed":False}
