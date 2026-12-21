"""Unified bounded payment and accounting worker; no provider mutations."""
import argparse
import collections
import json
import os
import sqlite3
import time
from pathlib import Path
from finance_reconciliation_host import ReconciliationDatabase,reconcile_round
from operational_payment import operational_payment
from database_adapter import ADMISSION_LOG_SAFE
from verify_event import APP_SHOP_ID,exact_id
from event_codec import host_codec
from provider_reader import ProductionReader
from token_reader import read_token
import base64

class UnifiedDatabase(ReconciliationDatabase):
    def ready(self):
        return super().ready() and self.query("SELECT to_jsonb(to_regprocedure('pitacco_private.food99_claim_operational_payment()') IS NOT NULL AND to_regprocedure('pitacco_private.food99_verify_operational_payment(jsonb)') IS NOT NULL)") is True
    def claim_payment(self):
        return self.query("SELECT pitacco_private.food99_claim_operational_payment()")
    def verify_payment(self,candidate):
        raw=json.dumps(candidate,allow_nan=False,separators=(",",":")).encode()
        if not 0<len(raw)<=1048576:raise ValueError("invalid_candidate_size")
        payload=base64.b64encode(raw).decode("ascii")
        script=("SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
          "\\gset\n\\if :safe\n"
          "SELECT pitacco_private.food99_verify_operational_payment(convert_from(decode($1::text,'base64'),'UTF8')::jsonb)\n"
          "\\bind '"+payload+"'\n\\g\n\\else\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\n")
        result=self._execute(script,private_admission=True)
        if not isinstance(result,dict) or result.get("status") not in ("verified","duplicate"):
            raise RuntimeError("payment_write_unconfirmed")
        return result["status"]

def payment_round(db,reader,load_original,*,now=time.time,limit=3,project=operational_payment):
    if not 1<=limit<=5:raise ValueError("limit")
    counts=collections.Counter()
    for _ in range(limit):
        claim=db.claim_payment()
        if claim.get("status") in ("empty","disabled"):
            counts[claim["status"]]+=1;break
        if claim.get("status")!="claimed":raise RuntimeError("claim_unconfirmed")
        try:
            a=claim["admission"]
            if a.get("store_id")!=APP_SHOP_ID:raise ValueError("scope")
            oid=exact_id(a["provider_order_id"]);row=load_original(a)
            if row is None:counts["original_unavailable"]+=1;continue
            first=reader.detail(oid);second=reader.detail(oid)
            counts[db.verify_payment(project(a,row,first,second,now=int(now())))]+=1
        except (ValueError,KeyError,TypeError):counts["evidence_pending"]+=1
        except Exception:counts["retry"]+=1
    return dict(counts)

def main():
    p=argparse.ArgumentParser();p.add_argument("mode",choices=("check","once"));args=p.parse_args()
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077);db=UnifiedDatabase()
    if not db.ready() or not db.admission_privacy_ready():raise RuntimeError("unified_not_ready")
    if args.mode=="check":
        print("UNIFIED_FINANCE_HOST_READY");return
    source=Path("/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3")
    codec=host_codec();reader=ProductionReader(read_token)
    with sqlite3.connect(source.as_uri()+"?mode=ro",uri=True,timeout=2) as conn:
        conn.row_factory=sqlite3.Row
        def load(a):
            r=conn.execute("SELECT * FROM production_inbox WHERE body_sha256=? AND order_id=? AND event_type='orderNew' LIMIT 1",
              (a["event_digest"],a["provider_order_id"])).fetchone()
            if r is None:return None
            row=dict(r);row["payload"]=codec.open(row["payload"],row["body_sha256"]);return row
        # Keep the two lanes independent if one fails.
        counts={}
        for name,work in (("payment",payment_round),("accounting",reconcile_round)):
            try:counts[name]=work(db,reader,load,limit=2)
            except Exception:counts[name]={"retry":1}
    print("UNIFIED_FINANCE_ROUND",json.dumps(counts,sort_keys=True))
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("UNIFIED_FINANCE_BLOCKED") from None
