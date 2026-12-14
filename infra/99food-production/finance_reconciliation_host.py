#!/usr/bin/env python3
"""Host-only automatic financial reconciliation; bounded, no provider writes.

Run only with the candidate RPCs installed. This worker never enables
operational intake. A claim commits a persistent cooldown before network
access, so an unavailable API or unrecognized format cannot cause a hot loop.
"""
import argparse
import base64
import collections
import json
import os
import sqlite3
import time
from pathlib import Path

from database_adapter import Database,ADMISSION_LOG_SAFE
from event_codec import host_codec
from provider_reader import ProductionReader
from token_reader import read_token
from verify_event import APP_SHOP_ID,exact_id
from finance_promotion import prepare_finance_promotion
from pitacco_receipt import prepare_verified_own
from platform_receipt import prepare_platform_receipt

class ReconciliationDatabase(Database):
    def ready(self):
        return self.query("SELECT to_jsonb(to_regprocedure('pitacco_private.food99_claim_finance_reconciliation()') IS NOT NULL AND to_regprocedure('pitacco_private.food99_promote_operational_finance(jsonb)') IS NOT NULL)") is True
    def claim(self):
        return self.query("SELECT pitacco_private.food99_claim_finance_reconciliation()")
    def promote(self,candidate):
        raw=json.dumps(candidate,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()
        if not 0<len(raw)<=1048576:raise ValueError("invalid_candidate_size")
        payload=base64.b64encode(raw).decode("ascii")
        script=("SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
                "\\gset\n\\if :safe\n"
                "SELECT pitacco_private.food99_promote_operational_finance(convert_from(decode($1::text,'base64'),'UTF8')::jsonb)\n"
                "\\bind '"+payload+"'\n\\g\n"
                "\\else\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\n")
        result=self._execute(script,private_admission=True)
        if not isinstance(result,dict) or result.get("status") not in ("verified","duplicate"):
            raise RuntimeError("promotion_unconfirmed")
        return result["status"]

def reconcile_round(db,reader,load_original,*,now=time.time,limit=3,project=prepare_finance_promotion):
    if type(limit) is not int or not 1<=limit<=5:raise ValueError("invalid_limit")
    if not db.ready():return {"disabled":1}
    counts=collections.Counter()
    for _ in range(limit):
        claim=db.claim()
        if not isinstance(claim,dict):raise RuntimeError("claim_unconfirmed")
        status=claim.get("status")
        if status in ("empty","disabled"):
            counts[status]+=1;break
        if status!="claimed":raise RuntimeError("claim_unconfirmed")
        try:
            a=claim["admission"]
            if a.get("store_id")!=APP_SHOP_ID or a.get("state")!="unreconciled":
                raise ValueError("claim_scope")
            oid=exact_id(a["provider_order_id"])
            row=load_original(a)
            if row is None:
                counts["original_unavailable"]+=1;continue
            first=reader.detail(oid);second=reader.detail(oid)
            candidate=project(a,row,first,second,now=int(now()),
                              prepare_own=prepare_verified_own,prepare_platform=prepare_platform_receipt)
            counts[db.promote(candidate)]+=1
        except (ValueError,KeyError,TypeError):
            counts["evidence_pending"]+=1
        except Exception:
            # The transaction might have committed. The next due claim reads
            # the authoritative journal, never replays a provider mutation.
            counts["retry"]+=1
    return dict(counts)

def main():
    p=argparse.ArgumentParser();p.add_argument("mode",choices=("check","once"));args=p.parse_args()
    if os.geteuid()!=0:raise ValueError("root_required")
    os.umask(0o077)
    db=ReconciliationDatabase()
    if args.mode=="check":
        print("FINANCE_RECONCILIATION_READY" if db.ready() else "FINANCE_RECONCILIATION_DISABLED")
        return
    if not db.ready():
        print("FINANCE_RECONCILIATION_DISABLED");return
    source=Path("/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3")
    codec=host_codec();reader=ProductionReader(read_token)
    with sqlite3.connect(source.as_uri()+"?mode=ro",uri=True,timeout=2) as conn:
        conn.row_factory=sqlite3.Row
        def load(a):
            r=conn.execute("SELECT * FROM production_inbox WHERE body_sha256=? AND order_id=? AND event_type='orderNew' LIMIT 1",
                (a["event_digest"],a["provider_order_id"])).fetchone()
            if r is None:return None
            row=dict(r);row["payload"]=codec.open(row["payload"],row["body_sha256"])
            return row
        counts=reconcile_round(db,reader,load)
    print("FINANCE_RECONCILIATION_ROUND",json.dumps(counts,sort_keys=True))
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("FINANCE_RECONCILIATION_BLOCKED") from None
