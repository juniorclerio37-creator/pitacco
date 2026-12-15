"""Read the host-encrypted current token, checking binding and expiry.
No refresh, logging, or fallback to sandbox credentials.
"""
import json
import time
from cache_current_token import ROOT,TOKEN_NAME,check_private,decrypt
from provider_reader import token_value
from verify_event import unique_object
from shop_scope import LEGACY_SCOPE

def credential_location(scope=LEGACY_SCOPE):
    if scope==LEGACY_SCOPE:
        return ROOT,TOKEN_NAME
    if scope.connection_id is None:
        raise ValueError("credential_binding_required")
    # No fallback to the primary credential files.
    return ROOT/"accounts"/scope.connection_id,TOKEN_NAME+"-"+scope.connection_id

def read_token(*, now=time.time, load=None, scope=LEGACY_SCOPE):
    if load is None:
        root,name=credential_location(scope)
        if scope!=LEGACY_SCOPE:
            check_private(ROOT,0o700,True)
            check_private(ROOT/"accounts",0o700,True)
        check_private(root,0o700,True)
        load=lambda:decrypt(root/"auth-token.cred",name)
    d=json.loads(load(),object_pairs_hook=unique_object)
    if not isinstance(d,dict) or (d.get("app_id"),d.get("app_shop_id"),d.get("shop_id"))!=scope.provider_identity:
        raise ValueError("token_scope")
    if type(d.get("expiry")) is not int or d["expiry"]<=now()+30:
        raise ValueError("token_expired")
    return token_value(d.get("token"))
