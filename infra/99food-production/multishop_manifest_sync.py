"""Synchronize worker metadata from the authorized registry, never grant access.

A host-wide explicit opt-in remains required. No provider calls, SQL writes,
credential rotation, worker restarts or legacy service changes.
"""
import argparse
import fcntl
import json
import os
from multishop_runtime import (MANIFEST, load_manifest, validate_records,
                               scoped_secret, scoped_codec, private_root)
from multishop_registry_gate import SQL
from cache_current_token import ROOT, check_private
from database_adapter import Database
from token_renewal_host import HostRenewal, atomic_write

FIELDS = frozenset(("store_id","connection_id","app_id","app_shop_id","shop_id",
                    "slot","environment","authorized","cutover","actions","logistics"))

def checked_registry(rows):
    records = validate_records(rows)
    if any(set(r) != FIELDS for _,r in records.values()):
        raise ValueError("registry_fields")
    return records

def check_vault(scope):
    private_root(scope)
    secret = scoped_secret(scope)
    if any(not 33 <= x <= 126 for x in secret):
        raise ValueError("secret_format")
    scoped_codec(scope)
    # A validly bound but expired token remains eligible for the renewal lane.
    # Mutation lanes themselves enforce expiry and refresh intent.
    if HostRenewal(scope=scope).inspect()["expiry"] <= 0:
        raise ValueError("token_expiry")
    return True

def synchronize(manifest, query, verify=check_vault):
    if manifest.get("enabled") is not True:
        return manifest, {"status":"disabled"}
    before = checked_registry(query(SQL))
    eligible = {}
    unavailable = 0
    for cid,(scope,row) in before.items():
        try:
            if verify(scope) is not True:
                raise ValueError("vault_unconfirmed")
        except Exception:
            unavailable += 1
            continue
        eligible[cid] = (scope,row)
    # Revocations and edits during inspection must never be published.
    after = checked_registry(query(SQL))
    accounts = [row for cid,(scope,row) in sorted(eligible.items())
                if after.get(cid) == (scope,row)]
    proposed = {"version":1,"enabled":True,"accounts":accounts}
    return proposed, {"status":"checked","eligible":len(accounts),
                      "vault_unavailable":unavailable,
                      "changed_during_check":len(eligible)-len(accounts)}

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=("check","once"))
    args=parser.parse_args()
    if os.geteuid()!=0:
        raise ValueError("root_required")
    if os.environ.get("PITACCO_99FOOD_MULTISHOP_MANIFEST_SYNC_ENABLED")!="true":
        print("99FOOD_MULTISHOP_MANIFEST_SYNC_DISABLED");return
    os.umask(0o077)
    check_private(ROOT,0o700,True)
    fd=os.open(ROOT/".manifest-sync.lock",os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"r+") as lock:
        check_private(ROOT/".manifest-sync.lock",0o600)
        try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            print("99FOOD_MULTISHOP_MANIFEST_SYNC_BUSY");return
        old=load_manifest()
        new,result=synchronize(old,Database().query)
        # Detect operator edits while inspecting accounts. Operator tooling
        # must use the same lock; never silently restore an enabled manifest.
        if load_manifest()!=old:
            raise ValueError("manifest_changed")
        if args.mode=="once" and new!=old:
            atomic_write(MANIFEST,json.dumps(new,sort_keys=True,separators=(",",":")).encode())
        print("99FOOD_MULTISHOP_MANIFEST_SYNC "+json.dumps(result,sort_keys=True),flush=True)
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_MULTISHOP_MANIFEST_SYNC_BLOCKED") from None
