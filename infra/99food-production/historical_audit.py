#!/usr/bin/env python3
"""Read-only historical audit of completed unadmitted orders.
Uses live v4 validators for the original event, and official detail twice.
No customer data, order IDs, or token output; no provider or DB mutations.
"""
import collections,json,re,sqlite3,time
from pathlib import Path
from database_adapter import Database,uid
from event_codec import host_codec
from provider_reader import ProductionReader
from token_reader import read_token
from project_order import request_id
from verify_event import APP_SHOP_ID,exact_id,decode_event
from operational_admission import operational_detail
from historical_recovery import historical_candidate
from pitacco_receipt import prepare_receipt,prepare_verified_own
from platform_receipt import prepare_platform_receipt

def original_reasons(row,mode):
    raw=row["payload"];oid=exact_id(row["order_id"])
    original={"errno":0,"data":decode_event(raw)["data"]}
    try:
        if mode=="own":
            legacy=prepare_receipt(original,oid)
            if legacy.get("receipt") is not None and not legacy.get("review"):
                return ["original_legacy_verified"]
            result=prepare_verified_own(original,oid,raw)
        elif mode=="platform":result=prepare_platform_receipt(original,oid,raw)
        else:return ["pickup_contract"]
        if result.get("receipt") is not None and not result.get("review"):
            return ["original_verified"]
        return [x for x in result.get("review",[]) if isinstance(x,str) and re.fullmatch("[a-z0-9_]{1,100}",x)] or ["original_not_verified"]
    except ValueError as e:
        reason=str(e)
        return [reason if re.fullmatch("[a-z0-9_]{1,100}",reason) else "original_projection_error"]
    except Exception:return ["original_projection_unconfirmed"]

def main():
    now=int(time.time());p=Path("/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3")
    counts=collections.Counter();db=Database();reader=ProductionReader(read_token);codec=host_codec()
    with sqlite3.connect(p.as_uri()+"?mode=ro",uri=True,timeout=2) as conn:
        conn.row_factory=sqlite3.Row
        ids=conn.execute("""SELECT order_id FROM production_inbox WHERE event_type='orderNew'
            AND state='review' AND provider_timestamp BETWEEN ? AND ? AND order_id IS NOT NULL
            GROUP BY order_id ORDER BY min(received_at) ASC LIMIT 50""",(now-86400,now+30)).fetchall()
        checked=0
        for (oid,) in ids:
            try:
                oid=exact_id(oid)
                req=request_id(oid)
                if db.admitted(oid,req):
                    counts["already_admitted"]+=1;continue
                # Admission absence is not sufficient: check real order table too.
                existing=db.query("SELECT to_jsonb(count(*)) FROM public.orders WHERE store_id="+uid(APP_SHOP_ID)+" AND (request_id="+uid(req)+" OR (source='99food' AND receipt->>'external_order_id'='"+oid+"'))")
                if type(existing) is not int:raise RuntimeError("order_lookup_unconfirmed")
                if existing:
                    counts["existing_order_without_admission"]+=1;continue
                counts["missing_in_orders"]+=1
                if checked>=5:counts["probe_deferred"]+=1;continue
                checked+=1
                latest=conn.execute("SELECT * FROM production_inbox WHERE event_type='orderNew' AND order_id=? ORDER BY provider_timestamp DESC,received_at DESC,body_sha256 DESC LIMIT 1",(oid,)).fetchone()
                row=dict(latest)
                if row["state"]!="review":counts["newer_event"]+=1;continue
                row["payload"]=codec.open(row["payload"],row["body_sha256"])
                first=reader.detail(oid);op=operational_detail(first,oid)
                if op["status"]!=600:
                    counts["other_status_"+str(op["status"])]+=1;continue
                second=reader.detail(oid)
                evidence=historical_candidate(row,first,second,now=int(time.time()))
                counts["completed_missing_verified"]+=1
                print("HISTORICAL_SAMPLE",json.dumps({"mode":evidence["mode"],
                    "original_reasons":original_reasons(row,evidence["mode"]),
                    "original_finance_cents":evidence["original_finance_cents"],
                    "final_finance_cents":evidence["final_finance_cents"]},sort_keys=True))
            except ValueError:counts["evidence_invalid"]+=1
            except Exception:counts["unconfirmed"]+=1
    print("HISTORICAL_AUDIT",json.dumps(dict(counts),sort_keys=True))
    print("HISTORICAL_AUDIT_OK")
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("HISTORICAL_AUDIT_BLOCKED") from None
