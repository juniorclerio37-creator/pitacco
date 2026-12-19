#!/usr/bin/env python3
"""Post only the three previously captured and financially validated orders.

Run an all-three rollback rehearsal before any persistent posting. The same
SQL, evidence and side-effect assertions apply in the real transaction.
No provider POST, no permanent function, no disabled triggers.
"""
import base64
import json
import sqlite3
from pathlib import Path
from database_adapter import Database,ADMISSION_LOG_SAFE,uid
from event_codec import host_codec
from verify_event import APP_SHOP_ID
from historical_posting import prepare_historical_post
from pitacco_receipt import prepare_verified_own
from platform_receipt import prepare_platform_receipt

EXPECTED={"posted":3,"base_cents":8122,"own":1,"marketplace":2}

def build_candidates(db):
    journals=db.query("SELECT coalesce(jsonb_agg(to_jsonb(j) ORDER BY event_timestamp),'[]'::jsonb) FROM (SELECT store_id,provider_order_id,request_id,event_digest,event_timestamp,evidence,state FROM pitacco_private.food99_historical_recovery WHERE state='captured' AND store_id="+uid(APP_SHOP_ID)+" ORDER BY event_timestamp LIMIT 4) j")
    if not isinstance(journals,list) or len(journals)!=3:
        raise ValueError("expected_three_captured")
    codec=host_codec()
    p=Path("/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3")
    candidates=[]
    with sqlite3.connect(p.as_uri()+"?mode=ro",uri=True,timeout=2) as conn:
        conn.row_factory=sqlite3.Row
        for j in journals:
            row=conn.execute("SELECT * FROM production_inbox WHERE body_sha256=? AND order_id=? AND event_type='orderNew' LIMIT 1",(j["event_digest"],j["provider_order_id"])).fetchone()
            if row is None:raise ValueError("original_missing")
            row=dict(row);row["payload"]=codec.open(row["payload"],row["body_sha256"])
            if db.admitted(j["provider_order_id"],j["request_id"]):raise ValueError("already_admitted")
            candidates.append(prepare_historical_post(j,row,prepare_verified_own,prepare_platform_receipt))
    return candidates

def transaction(db,sql,candidates,commit):
    payload=base64.b64encode(json.dumps(candidates,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()).decode("ascii")
    if len(payload)>3000000:raise ValueError("payload_size")
    script=("BEGIN;\nSELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
            "\\gset\n\\if :safe\n"+sql+"\n"
            "SELECT pg_temp.food99_post_history(convert_from(decode($1::text,'base64'),'UTF8')::jsonb)\n"
            "\\bind '"+payload+"'\n\\g\n"
            +("COMMIT;\n" if commit else "ROLLBACK;\n")
            +"\\else\nROLLBACK;\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\n")
    result=db._execute(script,private_admission=True)
    if result!=EXPECTED:raise RuntimeError("unexpected_transaction_result")
    return result

def main():
    import argparse
    p=argparse.ArgumentParser()
    p.add_argument("--post",action="store_true")
    args=p.parse_args()
    db=Database()
    candidates=build_candidates(db)
    sql=Path(__file__).with_name("99food-historical-post-three.sql").read_text()
    result=transaction(db,sql,candidates,False)
    print("HISTORY_ROLLBACK_OK",json.dumps(result,sort_keys=True),flush=True)
    if not args.post:return
    result=transaction(db,sql,candidates,True)
    print("HISTORY_POSTED",json.dumps(result,sort_keys=True),flush=True)
    verification=db.query("SELECT jsonb_build_object('posted',count(*),'completed',count(*) FILTER (WHERE o.status='accepted' AND o.preparation_status='completed' AND o.receipt->'provider_status'='600'::jsonb),'delivery_rows',count(*) FILTER (WHERE EXISTS(SELECT 1 FROM public.deliveries d WHERE d.order_id=o.id)),'print_rows',count(*) FILTER (WHERE EXISTS(SELECT 1 FROM public.print_jobs p WHERE p.order_id=o.id)),'merchant_push_rows',count(*) FILTER (WHERE EXISTS(SELECT 1 FROM pitacco_private.merchant_push_outbox p WHERE p.order_id=o.id))) FROM pitacco_private.food99_historical_recovery h JOIN public.orders o ON o.id=h.posted_order_id JOIN pitacco_private.food99_production_admissions a ON a.order_id=o.id AND a.request_id=h.request_id WHERE h.store_id="+uid(APP_SHOP_ID)+" AND h.state='posted'")
    print("HISTORY_POST_VERIFY",json.dumps(verification,sort_keys=True))
    if verification!={"posted":3,"completed":3,"delivery_rows":0,"print_rows":0,"merchant_push_rows":0}:
        raise RuntimeError("post_verification_unconfirmed")
    print("HISTORICO_99FOOD_RESTAURADO")

if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("HISTORY_POST_BLOCKED_OR_UNCONFIRMED") from None
