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
