#!/usr/bin/env python3
"""Read-only compatibility check for the installed production v4 worker.

No admission, no POST, no ACK, no raw payload output or changes to the inbox.
Run in the active v4 Python environment; bounded to at most 5 official orders.
"""
import argparse
import collections
import hashlib
import inspect
import sqlite3
import time
from pathlib import Path
from operational_admission import verified_operational_candidate
from verify_event import exact_id
from project_order import request_id
from event_codec import host_codec
from database_adapter import Database
from provider_reader import ProductionReader
from token_reader import read_token
from admission_worker import process_new_order

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument("--limit",type=int,default=3,choices=range(1,6))
    args=ap.parse_args()
    path=Path("/var/lib/pitacco-99food-production/inbox")
    source=path/"production-inbox-encrypted.sqlite3"
    now=int(time.time())
    with sqlite3.connect(source.as_uri()+"?mode=ro",uri=True,timeout=2) as conn:
        groups=conn.execute("SELECT state,count(*) FROM production_inbox WHERE event_type='orderNew' AND provider_timestamp>=? GROUP BY state",(now-86400,)).fetchall()
        ids=conn.execute("""SELECT order_id FROM production_inbox
          WHERE state='review' AND event_type='orderNew'
          AND provider_timestamp BETWEEN ? AND ?
          GROUP BY order_id ORDER BY max(received_at) DESC LIMIT ?""",(now-86400,now+30,args.limit)).fetchall()
    print("ORDERNEW_24H",dict(groups))
    print("RECOVER_ACCEPTED_SUPPORTED","recover_accepted" in inspect.signature(process_new_order).parameters)
    print("REVIEW_SAMPLE",len(ids))
    if not ids:return
    # Access original only via installed encrypted codec; no original content printed.
    codec=host_codec()
    db=Database()
    reader=ProductionReader(read_token)
    counts=collections.Counter()
    for (oid,) in ids:
        try:
            oid=exact_id(oid)
            if db.admitted(oid,request_id(oid)) is True:
                counts["already_admitted"]+=1
                continue
            with sqlite3.connect(source.as_uri()+"?mode=ro",uri=True,timeout=2) as conn:
                conn.row_factory=sqlite3.Row
                latest=conn.execute("SELECT * FROM production_inbox WHERE order_id=? AND event_type='orderNew' ORDER BY provider_timestamp DESC,received_at DESC,body_sha256 DESC LIMIT 1",(oid,)).fetchone()
            row=dict(latest) if latest is not None else None
            if not row or row.get("state")!="review":
                counts["not_review"]+=1
                continue
            row["payload"]=codec.open(row["payload"],row["body_sha256"])
            first=reader.detail(oid)
            second=reader.detail(oid)
            candidate=verified_operational_candidate(row,first,second,now=int(time.time()))
            counts["operational_verified_"+candidate["operational"]["mode"]]+=1
        except ValueError:
            counts["operational_not_verified"]+=1
        except Exception:
            counts["read_unconfirmed"]+=1
    print("REVIEW_SAMPLE_RESULT",dict(counts))
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("OPERATIONAL_PROBE_BLOCKED") from None
