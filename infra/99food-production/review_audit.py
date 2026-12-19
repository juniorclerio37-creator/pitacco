#!/usr/bin/env python3
"""Bounded, read-only review audit. No phone, address, token, or raw order output."""
import collections,inspect,json,sqlite3,time
from pathlib import Path
from database_adapter import Database
from event_codec import host_codec
from provider_reader import ProductionReader
from token_reader import read_token
from verify_event import exact_id
from project_order import request_id
from operational_admission import operational_detail
from operational_receipt import prepare_operational_receipt
from admission_worker import process_new_order

def main():
    now=int(time.time())
    p=Path("/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3")
    with sqlite3.connect(p.as_uri()+"?mode=ro",uri=True,timeout=2) as conn:
        conn.row_factory=sqlite3.Row
        ids=conn.execute("""SELECT order_id FROM production_inbox WHERE event_type='orderNew'
            AND state='review' AND provider_timestamp BETWEEN ? AND ? AND order_id IS NOT NULL
            GROUP BY order_id ORDER BY min(received_at) ASC LIMIT 50""",(now-86400,now+30)).fetchall()
        db=Database()
        codec=host_codec()
        reader=ProductionReader(read_token)
        counts=collections.Counter()
        checked=0
        for (oid,) in ids:
            try:
                oid=exact_id(oid)
                if db.admitted(oid,request_id(oid)) is True:
                    counts["already_admitted"]+=1
                    continue
                counts["not_admitted"]+=1
                if checked>=5:
                    counts["deferred_probe"]+=1
                    continue
                checked+=1
                row=conn.execute("""SELECT * FROM production_inbox WHERE order_id=? AND event_type='orderNew'
                    ORDER BY provider_timestamp DESC,received_at DESC,body_sha256 DESC LIMIT 1""",(oid,)).fetchone()
                row=dict(row)
                if row["state"]!="review":
                    counts["newer_event"]+=1
                    continue
                row["payload"]=codec.open(row["payload"],row["body_sha256"])
                first=reader.detail(oid)
                op=operational_detail(first,oid)
                status=op["status"]
                counts["official_status_"+str(status)]+=1
                if status not in (100,200):
                    continue
                if status==100 and int(time.time())-row["provider_timestamp"]>250:
                    counts["expired_new"]+=1
                    continue
                second=reader.detail(oid)
                staged=prepare_operational_receipt(row,first,second,now=int(time.time()))
                r=staged["receipt"];e=staged["finance_evidence"]
                def no_write(*args):
                    return {"status":"admitted"}
                class Cached:
                    def __init__(self):self.values=iter((first,second))
                    def detail(self,oid):return next(self.values)
                try:
                    legacy=process_new_order(row,Cached(),no_write,enabled=True,recover_accepted=(status==200))
                    legacy_status=legacy.get("status","unconfirmed")
                except Exception:legacy_status="unconfirmed"
                counts["operational_verified"]+=1
                print("UNIMPORTED_SAMPLE",json.dumps({
                    "mode":op["mode"],"status":status,"legacy_simulation":legacy_status,
                    "amounts_cents":e["amounts_cents"],"fees_cents":e["fees_cents"],
                    "payment_method":e["payment_method"],"payment_channel":e["payment_channel"],
                    "own_destination_available":bool(r.get("provider_dispatch") and r.get("address")),
                    "real_contact_available":bool(r.get("customer_phone"))
                },sort_keys=True))
            except ValueError:counts["evidence_invalid"]+=1
            except Exception:counts["read_unconfirmed"]+=1
    print("REVIEW_AUDIT",json.dumps(dict(counts),sort_keys=True))
    print("REVIEW_AUDIT_OK")
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("REVIEW_AUDIT_BLOCKED") from None
