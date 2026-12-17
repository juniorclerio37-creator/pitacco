#!/usr/bin/env python3
"""Connect the private inbox to the production database, host-only.

No receiver or acknowledgement is enabled here. Cancellation is reconciled against official detail; native delivery status is reconciled separately; unsupported events
remain pending for further processing.
"""
import argparse
import fcntl
import hashlib
import os
import time
from pathlib import Path
from database_adapter import Database
from inbox import Inbox
from event_codec import host_codec
from admission_worker import process_new_order
from scoped_operational_admission import process as process_operational
from cancel_reconciliation import reconcile
from partner_reconciliation import reconcile_queue
from native_recovery import recover as recover_native
from project_order import request_id
from provider_reader import ProductionReader
from token_reader import read_token
from token_renewal_host import mutation_token
from verify_event import APP_ID,APP_SHOP_ID,SHOP_ID,decode_event,exact_id
from shop_scope import LEGACY_SCOPE

def cycle(inbox,db,reader,*,enabled=False,scope=LEGACY_SCOPE):
    if any(getattr(x,'scope',LEGACY_SCOPE)!=scope for x in (inbox,db,reader)):
        raise ValueError('adapter_scope')
    if not enabled or db.admission_enabled() is not True:
        return {"status":"disabled"}
    row=inbox.pending_order()
    if row is None:
        cancellation=reconcile(inbox,db,reader,scope=scope)
        if cancellation["status"]!="empty":
            return cancellation
        return reconcile_queue(inbox,db,reader,scope=scope)
    return process_order(row,inbox,db,reader,scope=scope)

def process_order(row,inbox,db,reader,*,scope=LEGACY_SCOPE):
    if any(getattr(x,'scope',LEGACY_SCOPE)!=scope for x in (inbox,db,reader)):
        raise ValueError('adapter_scope')
    if row is None:return {"status":"empty"}
    raw=row["payload"]
    digest=row["body_sha256"]
    if not isinstance(raw,bytes) or hashlib.sha256(raw).hexdigest()!=digest:
        raise ValueError("event_integrity")
    event=decode_event(raw)
    oid=exact_id(row["order_id"])
    if (row["app_id"],row["app_shop_id"],row["shop_id"])!=scope.provider_identity or row["event_type"]!="orderNew" or event["type"]!="orderNew" or exact_id(event["app_id"])!=scope.app_id or event["app_shop_id"]!=scope.app_shop_id or exact_id(event["data"]["order_id"])!=oid or event["timestamp"]!=row["provider_timestamp"]:
        raise ValueError("event_scope")
    # Recover safely after a crash between the database commit and inbox update.
    try:
        already=db.admitted(oid,request_id(oid,scope=scope))
    except RuntimeError:
        if scope==LEGACY_SCOPE:raise
        inbox.defer_order(digest)
        return {"status":"deferred"}
    if already is True:
        result={"status":"duplicate"}
    else:
        try:
            # Existing verified-receipt path remains the default. If the
            # scoped operational lane is enabled, incomplete finance must not
            # prevent a valid order from entering the shared operation.
            attempted=False
            def tracked_admit(*args):
                nonlocal attempted
                attempted=True
                return db.admit(*args)
            try:
                result=process_new_order(row,reader,tracked_admit if scope!=LEGACY_SCOPE else db.admit,enabled=True,scope=scope)
            except ValueError:
                if scope==LEGACY_SCOPE:raise
                if attempted:raise RuntimeError("admission_write_unconfirmed") from None
                result={"status":"review"}
            if result["status"] in ("review","expired") and scope!=LEGACY_SCOPE and db.operational_enabled() is True:
                if attempted:raise RuntimeError("admission_write_unconfirmed")
                # A concurrent worker may have committed since the first check.
                if db.admitted(oid,request_id(oid,scope=scope)) is True:
                    result={"status":"duplicate"}
                else:
                    attempted=False
                    def tracked_operational(*args):
                        nonlocal attempted
                        attempted=True
                        return db.admit_operational(*args)
                    try:
                        result=process_operational(row,reader,tracked_operational,scope=scope)
                    except ValueError:
                        # Distinguish malformed evidence from an uncertain write.
                        if attempted:raise RuntimeError("operational_admission_unconfirmed") from None
                        # Optional or temporarily incomplete official detail
                        # may be corrected on the next read. The signed event
                        # is still bounded by the original recovery window.
                        if row["provider_timestamp"]>=time.time()-86400:
                            result={"status":"retry"}
                        else:
                            result={"status":"expired"}
                    if result.get("reason")=="provider_detail_changed":
                        result={"status":"retry"} if row["provider_timestamp"]>=time.time()-86400 else {"status":"expired"}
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
        inbox.defer_order(digest)
        return {"status":"deferred"}
    if status in ("admitted","duplicate","review","expired"):
        if inbox.finish_order(digest,"done" if status in ("admitted","duplicate") else "review") is not True:
            raise RuntimeError("inbox_disposition_unconfirmed")
    return {"status":status}

def recover_reviewed_order(inbox,db,reader,*,scope):
    if scope==LEGACY_SCOPE or db.operational_enabled() is not True:return {"status":"disabled"}
    row=inbox.claim_reviewed_order()
    if row is None:return {"status":"empty"}
    oid=exact_id(row["order_id"])
    if db.admitted(oid,request_id(oid,scope=scope)) is True:
        result={"status":"duplicate"}
    else:
        result=process_operational(row,reader,db.admit_operational,scope=scope)
    if result["status"] in ("admitted","duplicate"):
        if not inbox.finish_reviewed_order(row["body_sha256"]):raise RuntimeError("review_disposition_unconfirmed")
    return result

def run_round(inbox,db,reader,*,enabled=False,scope=LEGACY_SCOPE):
    if any(getattr(x,'scope',LEGACY_SCOPE)!=scope for x in (inbox,db,reader)):
        raise ValueError('adapter_scope')
    # Each lane gets a turn, even if new orders or cancellation events pile up.
    if not enabled or db.admission_enabled() is not True:
        return {"status":"disabled"}
    results={}
    lanes=(
        ("partner",lambda:reconcile_queue(inbox,db,reader,scope=scope)),
        ("cancel",lambda:reconcile(inbox,db,reader,scope=scope)),
        ("order",lambda:process_order(inbox.pending_order(),inbox,db,reader,scope=scope)),
        ("recovery",lambda:recover_native(inbox,db,reader,scope=scope)))
    if scope!=LEGACY_SCOPE:
        lanes=(lanes[2],lanes[1],lanes[0],lanes[3])
    for lane,work in lanes:
        try:results[lane]=work()["status"]
        except Exception:results[lane]="retry"
    if scope!=LEGACY_SCOPE:
        try:results["review_recovery"]=recover_reviewed_order(inbox,db,reader,scope=scope)["status"]
        except Exception:results["review_recovery"]="retry"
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
        db=Database()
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
