#!/usr/bin/env python3
"""Prepare a private staged receiver registry from exact live authorizations.

No credential extraction, network calls, service restart or activation.
The staged file is NOT the running systemd credential. A separate verified
deployment must reconcile its credential set and reload the receiver.
"""
import json
import os
import tempfile
from pathlib import Path
from cache_current_token import ROOT,check_private
from database_adapter import Database
from multishop_runtime import load_manifest,verified_accounts

TARGET=ROOT/"multishop-receiver-registry.staged.json"

def snapshot(manifest,db):
    accounts=verified_accounts(manifest,db)
    fields=("store_id","connection_id","app_id","app_shop_id","shop_id","slot",
            "environment","authorized","cutover","actions","logistics")
    rows=[{k:r[k] for k in fields} for _,r in accounts.values()]
    rows.sort(key=lambda r:r["connection_id"])
    return rows

def stage(rows,target=TARGET):
    check_private(target.parent,0o700,True)
    if target.exists() or target.is_symlink():check_private(target,0o600)
    fd,name=tempfile.mkstemp(prefix=".registry-",dir=target.parent)
    try:
        with os.fdopen(fd,"w",encoding="utf-8") as out:
            os.fchmod(out.fileno(),0o600)
            json.dump(rows,out,sort_keys=True,separators=(",",":"))
            out.write("\n");out.flush();os.fsync(out.fileno())
        os.replace(name,target)
        directory=os.open(target.parent,os.O_RDONLY|os.O_DIRECTORY)
        try:os.fsync(directory)
        finally:os.close(directory)
    finally:
        if os.path.exists(name):os.unlink(name)

def main():
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    manifest=load_manifest()
    rows=snapshot(manifest,Database())
    stage(rows)
    print(json.dumps({"staged":len(rows),"configured":len(manifest["accounts"]),
                      "receiver_reloaded":False,"activated":False},sort_keys=True))
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_MULTISHOP_REGISTRY_STAGE_BLOCKED") from None
