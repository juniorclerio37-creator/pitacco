#!/usr/bin/env python3
"""Host-only production preparation worker. Default mode is read-only check.
Run --once only after the independent production admission/actions gates are on.
Cancellation requires confirmed official terminal status and preserves custody.
"""
import argparse
import fcntl
import os
import time
from pathlib import Path
from database_adapter import Database
from provider_reader import ProductionReader
from provider_writer import ProductionWriter
from token_reader import read_token
from token_renewal_host import mutation_token
from order_actions import execute

class Adapter:
    def __init__(self,db,reader,writer,job):
        self.db=db;self.reader=reader;self.writer=writer;self.job=job
        self.reserved=False
    def authorize(self,local,action,automatic):
        return (local==self.job["local"] and action==self.job["action"]
                and automatic is self.job["automatic"]
                and self.db.can_send(self.job["id"],self.reserved) is True)
    def detail(self,oid):return self.reader.detail(oid)
    def reserve(self,local,action,status,automatic):
        if self.reserved or not self.authorize(local,action,automatic):return None
        if self.db.reserve(self.job["id"]) is not True:return None
        self.reserved=True
        return self.job["id"]
    def send(self,path,params):
        if not self.reserved:raise ValueError("reservation_required")
        return self.writer.send(path,params)
    def record(self,id,state,errno):
        if not self.reserved or id!=self.job["id"]:raise ValueError("reservation_scope")
        return self.db.record(id,state,errno)
    def commit(self,id,local,status,transition):
        if not self.reserved or id!=self.job["id"] or local!=self.job["local"]:
            raise ValueError("reservation_scope")
        if self.job['action']=='cancel':
            return self.db.reconcile_cancel(local['receipt']['external_order_id'],local['request_id'],status,int(time.time())).get('status') in ('cancelled','duplicate')
        return self.db.commit(id,status)

def cycle(db,reader,writer,*,enabled=False):
    p=db.preflight()
    if not enabled:return {"status":"checked","preflight":p}
    if p.get("enabled") is not True or p.get("orders_blocked")!="false" or p.get("plan_access")!="ready":
        return {"status":"disabled"}
    # Always admit fresh automatic intents even when older actions need review.
    db.enqueue_auto()
    skipped=[]
    last=None
    for _ in range(4):
        job=db.next_action(exclude=skipped)
        if job is None:return last or {"status":"empty"}
        if job.get("action") not in ("confirm","ready","cancel"):
            return {"status":"review"}
        adapter=Adapter(db,reader,writer,job)
        try:
            result=execute(job["local"],job["action"],adapter,
                           enabled=True,automatic=job["automatic"],reason_id=job.get("reason_id"),reason=job.get("reason"))
        except Exception:
            if adapter.reserved:
                raise
            result={"status":"review"}
        if not adapter.reserved and result["status"] in ("review","blocked"):
            db.defer_preflight(job["id"])
        # Once a provider write is reserved, never retry or bypass the journal.
        if adapter.reserved or result["status"] not in ("review","blocked"):
            return result
        skipped.append(job["id"])
        last=result
    return last or {"status":"empty"}

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("mode",choices=("check","once"))
    args=parser.parse_args()
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    lock=Path("/run/lock/pitacco-99food-production-actions.lock")
    fd=os.open(lock,os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"w") as f:
        fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)
        # Validate the stored token before touching a queue. Never print it.
        if args.mode=="check":
            token=read_token()
            result=cycle(Database(),ProductionReader(lambda:token),
                         ProductionWriter(lambda:token),enabled=False)
        else:
            # Keep the same token generation through detail, POST and evidence.
            with mutation_token() as token:
                result=cycle(Database(),ProductionReader(lambda:token),
                             ProductionWriter(lambda:token),enabled=True)
        print("99FOOD_PRODUCTION_ACTIONS_"+result["status"].upper())

if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_PRODUCTION_ACTIONS_BLOCKED") from None
