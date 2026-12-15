#!/usr/bin/env python3
"""Reuse the installed sandbox's persisted departure and fresh GPS workflow.
One bounded cycle; no activation, no invented ETA, no replay of uncertain POST.
The production journal and credentials remain isolated.
"""
import os
import time
import argparse
import fcntl
from database_adapter import Database
from provider_reader import ProductionReader
from provider_writer import ProductionWriter
from token_renewal_host import mutation_token
from own_delivery_executor import execute_own_delivery
from courier_code_adapter import CourierCodeAdapter
from shop_scope import LEGACY_SCOPE

def cycle(db,reader,writer,*,enabled=False,clock=time.time,scope=LEGACY_SCOPE):
    if enabled is not True:return {"status":"disabled"}
    if any(getattr(x,"scope",LEGACY_SCOPE)!=scope for x in (db,reader,writer)):
        return {"status":"review"}
    job=db.next_own_logistics()
    if job is None:return {"status":"idle"}
    if job.get("action") not in ("dispatch","track"):return {"status":"review"}
    d,a,action=job["delivery_id"],job["actor_id"],job["action"]
    try:
        return execute_own_delivery(d,a,action,
            CourierCodeAdapter(db,reader,writer,d,a,clock=clock,action=action,scope=scope),enabled=True,clock=clock,scope=scope)
    except Exception:
        return {"status":"review"}

def main():
    p=argparse.ArgumentParser();p.add_argument("mode",choices=("check","once"));args=p.parse_args()
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    if args.mode!="once" or os.environ.get("PITACCO_99FOOD_PRODUCTION_LOGISTICS_ENABLED")!="true":
        print("99FOOD_PRODUCTION_LOGISTICS_DISABLED");return
    fd=os.open("/run/lock/pitacco-99food-production-logistics.lock",os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"w") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        with mutation_token() as token:
            result=cycle(Database(),ProductionReader(lambda:token),
                ProductionWriter(lambda:token,own_delivery_enabled=True),enabled=True)
            print("99FOOD_PRODUCTION_LOGISTICS_"+result["status"].upper())
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_PRODUCTION_LOGISTICS_BLOCKED") from None
