#!/usr/bin/env python3
"""Connect the private inbox to the production database, host-only.

No receiver or acknowledgement is enabled here. Cancellation is reconciled against official detail; native delivery status is reconciled separately; unsupported events
remain pending for further processing.
"""
import argparse
import fcntl
import hashlib
import os
from pathlib import Path
from database_adapter import Database
from operational_database import OperationalDatabase
from direct_intake import process_direct_order
from inbox import Inbox
from event_codec import host_codec
from admission_worker import process_new_order
from cancel_reconciliation import reconcile
from partner_reconciliation import reconcile_queue
from native_recovery import recover as recover_native
from project_order import request_id
from provider_reader import ProductionReader
from token_reader import read_token
from token_renewal_host import mutation_token
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID,decode_event,exact_id

def cycle(inbox,db,reader,*,enabled=False):
    if not enabled or db.admission_enabled() is not True:
        return {"status":"disabled"}
    row=inbox.pending_order()
    if row is None:
        cancellation=reconcile(inbox,db,reader)
        if cancellation["status"]!="empty":
            return cancellation
        return reconcile_queue(inbox,db,reader)
    return process_order(row,inbox,db,reader)

def process_order(row,inbox,db,reader):
    if row is None:return {"status":"empty"}
    raw=row["payload"]
    digest=row["body_sha256"]
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=digest:
        raise ValueError("event_integrity")
    event=decode_event(raw)
    oid=exact_id(row["order_id"])
    if (row["app_id"],row["app_shop_id"],row["shop_id"])!=(APP_ID,APP_SHOP_ID,SHOP_ID) or row["event_type"]!="orderNew" or event["type"]!="orderNew" or exact_id(event["app_id"])!=APP_ID or event["app_shop_id"]!=APP_SHOP_ID or exact_id(event["data"]["order_id"])!=oid or event["timestamp"]!=row["provider_timestamp"]:
        raise ValueError("event_scope")
    # Recover safely after a crash between the database commit and inbox update.
    if db.admitted(oid,request_id(oid)) is True:
        result={"status":"duplicate"}
    else:
        try:
            if getattr(db,"operational_admission_enabled",lambda:False)() is True:
                result=process_direct_order(row,reader,db,process_new_order,enabled=True)
            else:
                result=process_new_order(row,reader,db.admit,enabled=True)
        except ValueError:
            # Unsupported/malformed provider detail requires review; a single
            # incompatible order must not block all later new orders.
            result={"status":"review"}
        except RuntimeError:
            # The transaction may have committed; next attempt checks durable
            # admission first. Never replay a merchant/provider mutation here.
            inbox.defer_order(digest)
            return {"status":"deferred"}
    status=result["status"]
    if status=="retry":
        if not inbox.defer_order(digest):raise RuntimeError("retry_unconfirmed")
        return {"status":"deferred"}
    if status in ("admitted","duplicate","review","expired"):
        if inbox.finish_order(digest,"done" if status in ("admitted","duplicate") else "review") is not True:
            raise RuntimeError("inbox_disposition_unconfirmed")
    return {"status":status}

def run_round(inbox,db,reader,*,enabled=False):
    # Each lane gets a turn, even if new orders or cancellation events pile up.
    if not enabled or db.admission_enabled() is not True:
        return {"status":"disabled"}
    results={}
    for lane,work in (
        ("partner",lambda:reconcile_queue(inbox,db,reader)),
        ("cancel",lambda:reconcile(inbox,db,reader)),
        ("order",lambda:process_order(inbox.pending_order(),inbox,db,reader)),
        ("recovery",lambda:recover_native(inbox,db,reader))):
        try:results[lane]=work()["status"]
        except Exception:results[lane]="retry"
    return {"status":"round","lanes":results}

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("mode",choices=("check","once"))
    args=parser.parse_args()
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    fd=os.open("/run/lock/pitacco-99food-production-intake.lock",os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"w") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        token=read_token()
        db=OperationalDatabase()
        if args.mode=="check":
            db.admission_enabled()
            print("99FOOD_PRODUCTION_INTAKE_CHECKED")
            return
        if db.admission_enabled() is not True:
            print("99FOOD_PRODUCTION_INTAKE_DISABLED")
            return
        inbox=Inbox(Path("/var/lib/pitacco-99food-production/inbox"),codec=host_codec())
        with mutation_token() as token:
            result=run_round(inbox,db,ProductionReader(lambda:token),enabled=True)
        print("99FOOD_PRODUCTION_INTAKE_"+result["status"].upper(), " ".join(k+"="+v for k,v in result.get("lanes",{}).items()))

if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_PRODUCTION_INTAKE_BLOCKED") from None
