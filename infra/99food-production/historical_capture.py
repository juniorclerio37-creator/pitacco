#!/usr/bin/env python3
"""Host-only capture of completed missing orders. No provider writes.

One bounded pass, using the verified encrypted original and two fresh
official reads. Capture private evidence only; no financial posting.
"""
import base64
import collections
import json
import sqlite3
import time
from pathlib import Path
from database_adapter import Database,ADMISSION_LOG_SAFE,uid
from event_codec import host_codec
from provider_reader import ProductionReader
from token_reader import read_token
from verify_event import APP_SHOP_ID,exact_id
from project_order import request_id
from historical_recovery import historical_candidate
from operational_admission import operational_detail

def capture(db,evidence):
    payload=base64.b64encode(json.dumps(evidence,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()).decode("ascii")
    if len(payload)>1400000:raise ValueError("evidence_size")
    script=("SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
            "\\gset\n\\if :safe\n"
            "SELECT pitacco_private.food99_capture_historical(convert_from(decode($1::text,'base64'),'UTF8')::jsonb)\n"
            "\\bind '"+payload+"'\n"
            "\\g\n\\else\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\n")
    result=db._execute(script,private_admission=True)
    if not isinstance(result,dict) or result.get("status") not in ("captured","already_captured","already_order"):
        raise RuntimeError("capture_unconfirmed")
    return result["status"]

def main():
    import argparse
    p=argparse.ArgumentParser()
    p.add_argument("--capture",action="store_true")
    args=p.parse_args()
    now=int(time.time())
    source=Path("/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3")
    db=Database();reader=ProductionReader(read_token);codec=host_codec();counts=collections.Counter()
    if args.capture and db.query("SELECT to_jsonb(to_regprocedure('pitacco_private.food99_capture_historical(jsonb)') IS NOT NULL)") is not True:
        raise RuntimeError("journal_missing")
    with sqlite3.connect(source.as_uri()+"?mode=ro",uri=True,timeout=2) as conn:
        conn.row_factory=sqlite3.Row
        ids=conn.execute("""SELECT order_id FROM production_inbox WHERE event_type='orderNew'
            AND state='review' AND provider_timestamp BETWEEN ? AND ? AND order_id IS NOT NULL
            GROUP BY order_id ORDER BY min(received_at) ASC LIMIT 50""",(now-86400,now+30)).fetchall()
        attempted=0
        for (oid,) in ids:
            try:
                oid=exact_id(oid);req=request_id(oid)
                if db.admitted(oid,req):
                    counts["already_admitted"]+=1;continue
                existing=db.query("SELECT to_jsonb(count(*)) FROM public.orders WHERE store_id="+uid(APP_SHOP_ID)+" AND (request_id="+uid(req)+" OR (source='99food' AND receipt->>'external_order_id'='"+oid+"'))")
                if type(existing) is not int:raise RuntimeError("order_lookup_unconfirmed")
                if existing:counts["already_order"]+=1;continue
                if attempted>=5:counts["deferred"]+=1;continue
                attempted+=1
                row=dict(conn.execute("SELECT * FROM production_inbox WHERE event_type='orderNew' AND order_id=? ORDER BY provider_timestamp DESC,received_at DESC,body_sha256 DESC LIMIT 1",(oid,)).fetchone())
                if row["state"]!="review":counts["newer_event"]+=1;continue
                row["payload"]=codec.open(row["payload"],row["body_sha256"])
                first=reader.detail(oid)
                if operational_detail(first,oid)["status"]!=600:
                    counts["not_completed"]+=1;continue
                second=reader.detail(oid)
                evidence=historical_candidate(row,first,second,now=int(time.time()))
                counts[capture(db,evidence) if args.capture else "verified"]+=1
            except Exception:
                counts["unconfirmed"]+=1
    print("HISTORY_CAPTURE",json.dumps(dict(counts),sort_keys=True))
    if counts["unconfirmed"]:raise SystemExit("HISTORY_CAPTURE_INCOMPLETE")
    print("HISTORY_CAPTURE_OK" if args.capture else "HISTORY_PREVIEW_OK")
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("HISTORY_CAPTURE_BLOCKED") from None
