"""Resolve courier requests from assigned delivery after JWT verification.

Do not accept marketplace or store IDs from the HTTP request. Never fall
back to legacy credentials if a scoped delivery is disabled or unavailable.
"""
from database_adapter import Database,ScopedOperationsDatabase,uid
from multishop_runtime import load_manifest,verified_accounts
from provider_reader import ProductionReader
from provider_writer import ProductionWriter
from token_renewal_host import mutation_token
from courier_code_adapter import courier_code
from shop_scope import LEGACY_SCOPE

def route_courier(delivery,actor,code,*,db=None,manifest_loader=load_manifest,token=mutation_token):
    db=db or Database()
    # Query the immutable identity even if disabled, to prevent fallback.
    enrolled=db.query("SELECT to_jsonb(exists(select 1 from public.deliveries d join pitacco_private.marketplace_order_identity_v2 x on x.order_id=d.order_id and x.store_id=d.store_id where d.id="+uid(delivery)+" and x.provider='99food'))")
    if enrolled is True:
        scope=db.resolve_delivery_scope(delivery,actor)
        if scope is None:return {"status":"blocked"}
        accounts=verified_accounts(manifest_loader(),db)
        current=accounts.get(scope.connection_id)
        if current is None or current[0]!=scope or current[1]["logistics"] is not True:return {"status":"blocked"}
        chosen=ScopedOperationsDatabase(scope)
    elif enrolled is False:
        scope=LEGACY_SCOPE;chosen=db
    else:return {"status":"blocked"}
    with token(scope=scope) as auth_token:
        return courier_code(delivery,actor,chosen,ProductionReader(lambda:auth_token,scope=scope),
                ProductionWriter(lambda:auth_token,scope=scope,own_delivery_enabled=True),
                enabled=True,code=code,scope=scope)
