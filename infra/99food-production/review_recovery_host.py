#!/usr/bin/env python3
"""Host-only bounded recovery of reviewed original orderNew events.
Requires the verified admission_worker with recover_accepted support.
Never sends a provider POST or modifies the original encrypted inbox.
"""
import argparse
import fcntl
import hashlib
import inspect
import os
import sqlite3
import time
from pathlib import Path

BASE=Path("/var/lib/pitacco-99food-production")
LOCK="/run/lock/pitacco-99food-production-review-recovery.lock"
MAX_AGE=86400
COOLDOWN=120

def eligible_ids(conn,state,now):
    rows=conn.execute("""SELECT order_id,max(received_at) FROM production_inbox
      WHERE event_type='orderNew' AND state='review' AND order_id IS NOT NULL
      AND provider_timestamp BETWEEN ? AND ? GROUP BY order_id
      ORDER BY min(received_at) ASC LIMIT 1000""",(now-MAX_AGE,now+30)).fetchall()
    retry=dict(state.execute("SELECT oid,retry_at FROM retry"))
    return [oid for oid,_ in rows if retry.get(oid,0)<=now]

def defer(state,oid,until):
    state.execute("INSERT INTO retry(oid,retry_at) VALUES(?,?) ON CONFLICT(oid) DO UPDATE SET retry_at=excluded.retry_at",(oid,until))
    state.commit()

def recover_one(row,db,reader,prepare,project,request_id,exact_id,now):
    oid=exact_id(row["order_id"])
    raw=row["payload"]
    ts=row["provider_timestamp"]
    if row["event_type"]!="orderNew" or row["state"]!="review" or type(ts) is not int or not now-MAX_AGE<=ts<=now+30 or not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=row["body_sha256"]:
        return "invalid_event",True
    if db.admitted(oid,request_id(oid)):
        return "already_admitted",True
    p=project(reader.detail(oid),oid)
    status=p["provider_status"]
    if status not in (100,200):
        # Do not reopen cancelled/completed or advanced orders. A noneligible
        # state can be checked again later, never forced into status 200.
        return "provider_state_ineligible",False
    if status==100 and now-ts>250:
        return "new_event_expired",False
    number=str(p["order_index"])
    def admit(store,request,digest,timestamp,receipt):
        if receipt.get("provider_status")!=status or receipt.get("external_order_number")!=number or request!=request_id(oid) or digest!=row["body_sha256"] or timestamp!=ts:
            raise ValueError("recovery_scope")
        return db.admit(store,request,digest,timestamp,receipt)
    r=prepare(row,reader,admit,enabled=True,recover_accepted=(status==200))
    value=r.get("status")
    if value in ("admitted","duplicate"):
        return value,True
    if value in ("review","expired","disabled"):
        return value,False
    return "unconfirmed",False

def main():
    from inbox import Inbox
    from event_codec import host_codec
    from database_adapter import Database
    from provider_reader import ProductionReader
    from token_reader import read_token
    from verify_event import exact_id
    from project_order import project,request_id
    from admission_worker import process_new_order
    ap=argparse.ArgumentParser()
    ap.add_argument("mode",choices=("check","once"))
    args=ap.parse_args()
    if os.geteuid()!=0:raise RuntimeError("root_required")
    os.umask(0o077)
    if "recover_accepted" not in inspect.signature(process_new_order).parameters:
        raise RuntimeError("verified_admission_required")
    # Recovery must never hold the live intake lock while doing provider GETs.
    # Admission is deduplicated transactionally by the database, not this lock.
    fd=os.open(LOCK,os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"w") as lock:
        try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            print("REVIEW_RECOVERY_BUSY");return
        db=Database()
        if not db.admission_enabled() or not db.admission_privacy_ready():
            print("REVIEW_RECOVERY_DISABLED");return
        path=BASE/"inbox"
        now=int(time.time())
        with sqlite3.connect((path/"production-inbox-encrypted.sqlite3").as_uri()+"?mode=ro",uri=True,timeout=2) as source:
            if args.mode=="check":
                count=source.execute("SELECT count(*) FROM production_inbox WHERE event_type='orderNew' AND state='review' AND provider_timestamp BETWEEN ? AND ?",(now-MAX_AGE,now+30)).fetchone()[0]
                print("REVIEW_RECOVERY_CHECK_OK recent_review="+str(count));return
            # Give fresh orders priority; skip this optional recovery cycle
            # whenever a live order is pending. Never delay the intake worker.
            if source.execute("SELECT 1 FROM production_inbox WHERE event_type='orderNew' AND state='pending' LIMIT 1").fetchone():
                print("REVIEW_RECOVERY_LIVE_INTAKE_PRIORITY");return
            with sqlite3.connect(BASE/"review-recovery.sqlite3",timeout=2) as state:
                state.execute("CREATE TABLE IF NOT EXISTS retry(oid TEXT PRIMARY KEY,retry_at INTEGER NOT NULL)")
                state.execute("DELETE FROM retry WHERE retry_at<?",(now-MAX_AGE,))
                state.commit()
                ids=eligible_ids(source,state,now)
                if not ids:
                    print("REVIEW_RECOVERY_IDLE");return
                # One attempt per tick; persist cooldown before network access.
                oid=ids[0]
                defer(state,oid,now+COOLDOWN)
                inbox=Inbox(path,codec=host_codec())
                row=inbox.original_native_event(oid,"orderNew")
                if row is None or row.get("state")!="review":
                    print("REVIEW_RECOVERY_NO_EVENT");return
                try:
                    status,terminal=recover_one(row,db,ProductionReader(read_token),process_new_order,project,request_id,exact_id,now)
                except Exception:
                    print("REVIEW_RECOVERY_RETRY");return
                if terminal:defer(state,oid,now+MAX_AGE)
                print("REVIEW_RECOVERY_"+status.upper())
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("REVIEW_RECOVERY_BLOCKED") from None
