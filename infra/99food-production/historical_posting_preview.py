#!/usr/bin/env python3
"""Read-only rehearsal of the three preserved historical records on live v4."""
import base64
import collections
import json
import sqlite3
from pathlib import Path
from database_adapter import Database,ADMISSION_LOG_SAFE,uid
from event_codec import host_codec
from verify_event import APP_SHOP_ID
from historical_posting import prepare_historical_post
from pitacco_receipt import prepare_verified_own
from platform_receipt import prepare_platform_receipt

def check_finance(db,receipt):
    raw=json.dumps(receipt,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()
    payload=base64.b64encode(raw).decode("ascii")
    script=("BEGIN READ ONLY;\nSELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
            "\\gset\n\\if :safe\n"
            "WITH r AS (SELECT convert_from(decode($1::text,'base64'),'UTF8')::jsonb AS receipt) "
            "SELECT jsonb_build_object('base_cents',pitacco_private.commission_product_base_by_source('99food',receipt),"
            "'native_base_cents',pitacco_private.food99_native_financial_basis(receipt),"
            "'payment_state',pitacco_private.courier_payment_details(receipt,CASE WHEN receipt->>'logistics'='loja' THEN (receipt->>'total')::numeric ELSE coalesce(pitacco_private.food99_native_financial_basis(receipt),0)::numeric/100 END)->>'state') FROM r\n"
            "\\bind '"+payload+"'\n\\g\n\\else\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\nROLLBACK;\n")
    return db._execute(script,private_admission=True)

def main():
    db=Database()
    journals=db.query("SELECT coalesce(jsonb_agg(to_jsonb(j) ORDER BY event_timestamp),'[]'::jsonb) FROM (SELECT store_id,provider_order_id,request_id,event_digest,event_timestamp,evidence,state FROM pitacco_private.food99_historical_recovery WHERE state='captured' AND store_id="+uid(APP_SHOP_ID)+" ORDER BY event_timestamp LIMIT 20) j")
    if not isinstance(journals,list):raise RuntimeError("history_lookup")
    codec=host_codec()
    p=Path("/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3")
    counts=collections.Counter();amounts=[]
    with sqlite3.connect(p.as_uri()+"?mode=ro",uri=True,timeout=2) as conn:
        conn.row_factory=sqlite3.Row
        for j in journals:
            try:
                row=conn.execute("SELECT * FROM production_inbox WHERE body_sha256=? AND order_id=? AND event_type='orderNew' LIMIT 1",(j["event_digest"],j["provider_order_id"])).fetchone()
                if row is None:counts["original_missing"]+=1;continue
                row=dict(row);row["payload"]=codec.open(row["payload"],row["body_sha256"])
                if db.admitted(j["provider_order_id"],j["request_id"]):counts["already_admitted"]+=1;continue
                candidate=prepare_historical_post(j,row,prepare_verified_own,prepare_platform_receipt)
                r=candidate["receipt"]
                v=check_finance(db,r)
                if not isinstance(v,dict) or type(v.get("base_cents")) is not int or v["base_cents"]<=0 or v.get("payment_state")!="paid":
                    counts["finance_unconfirmed"]+=1;continue
                if r["logistics"]=="marketplace" and v["native_base_cents"]!=v["base_cents"]:
                    counts["native_base_conflict"]+=1;continue
                amounts.append({"mode":r["logistics"],"base_cents":v["base_cents"],"original_total":r.get("total")})
                counts["ready_for_posting_rehearsal"]+=1
            except ValueError as e:
                allowed={"history_state","history_scope","history_identity","history_authority","event_integrity","event_scope","history_order_identity","history_items_changed","history_finance_identity","history_payment_unverified","history_refund","history_financial_change","original_receipt_not_verified","receipt_scope","receipt_payment"}
                counts[str(e) if str(e) in allowed else "projection_error"]+=1
            except Exception:counts["unconfirmed"]+=1
    print("HISTORICAL_POSTING_PREVIEW",json.dumps(dict(counts),sort_keys=True))
    print("HISTORICAL_VERIFIED_BASES",json.dumps(amounts,sort_keys=True))
    # Only names/definitions' fingerprints and event metadata are returned.
    triggers=db.query("SELECT coalesce(jsonb_agg(jsonb_build_object('name',t.tgname,'function',p.proname,'event',case when (t.tgtype & 4)<>0 then 'insert' else 'update_only' end,'hash',md5(pg_get_functiondef(p.oid))) ORDER BY t.tgname),'[]'::jsonb) FROM pg_trigger t JOIN pg_proc p ON p.oid=t.tgfoid WHERE t.tgrelid='public.orders'::regclass AND NOT t.tgisinternal AND t.tgenabled<>'D' AND (t.tgtype & 4)<>0")
    print("INSERT_TRIGGER_CONTRACT",json.dumps(triggers,separators=(",",":")))
    print("HISTORICAL_POSTING_PREVIEW_OK")
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("HISTORICAL_POSTING_PREVIEW_BLOCKED") from None
