"""Read the host-encrypted current token, checking binding and expiry.
No refresh, logging, or fallback to sandbox credentials.
"""
import json
import time
from cache_current_token import ROOT,TOKEN_NAME,check_private,decrypt
from provider_reader import token_value
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID,unique_object

def read_token(*, now=time.time, load=None):
    if load is None:
        check_private(ROOT,0o700,True)
        load=lambda:decrypt(ROOT/"auth-token.cred",TOKEN_NAME)
    d=json.loads(load(),object_pairs_hook=unique_object)
    if not isinstance(d,dict) or (d.get("app_id"),d.get("app_shop_id"),d.get("shop_id"))!=(APP_ID,APP_SHOP_ID,SHOP_ID):
        raise ValueError("token_scope")
    if type(d.get("expiry")) is not int or d["expiry"]<=now()+30:
        raise ValueError("token_expired")
    return token_value(d.get("token"))
