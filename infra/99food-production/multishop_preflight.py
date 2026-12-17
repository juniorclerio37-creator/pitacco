#!/usr/bin/env python3
"""Read-only preflight for the scoped services. Never enables gates or posts."""
import os
from pathlib import Path
from multishop_runtime import load_manifest,verified_accounts,private_root,scoped_codec,scoped_secret
from database_adapter import Database
from token_reader import read_token
from provider_reader import ProductionReader

def check(manifest,db,*,inspect=None):
    if manifest.get("enabled") is not True:return {"status":"disabled","configured":len(manifest["accounts"]),"verified":0}
    accounts=verified_accounts(manifest,db)
    if inspect is None:
        def inspect(scope):
            private_root(scope)
            scoped_codec(scope)
            scoped_secret(scope)
            token=read_token(scope=scope)
            # Read only the official shop detail. No token GET/refresh or POST.
            ProductionReader(lambda:token,scope=scope).store()
            return True
    good=0
    for scope,_ in accounts.values():
        try:
            if inspect(scope) is True:good+=1
        except Exception:pass
    return {"status":"ready" if good==len(manifest["accounts"]) and good>0 else "review",
            "configured":len(manifest["accounts"]),"verified":good}

def main():
    if os.geteuid()!=0:raise ValueError("root_required")
    import json
    result=check(load_manifest(),Database())
    print(json.dumps(result,sort_keys=True),flush=True)
    if result["status"]=="review":raise SystemExit(1)
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_MULTISHOP_PREFLIGHT_BLOCKED") from None
