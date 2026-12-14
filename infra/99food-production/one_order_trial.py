"""Opt-in one-order homologation. No provider POST and no synthetic order.
A real, newly authenticated order with known payment is selected. If any
precondition is unavailable, ordinary intake is used; a database write with
unknown outcome is retried only through durable deduplication.
"""
import base64
import json
import time
from database_adapter import ADMISSION_LOG_SAFE,uid
from operational_receipt import prepare_operational_receipt
from operational_payment import operational_payment
from project_order import request_id,field,item
from finance_reconciliation import reconciliation_evidence
from verify_event import APP_SHOP_ID,exact_id,decode_event

def trial_window(db):
    return db.query("SELECT to_jsonb(coalesce((SELECT enabled AND operational_admission_enabled AND operational_trial_until>clock_timestamp() FROM pitacco_private.food99_production_pilot WHERE store_id="+uid(APP_SHOP_ID)+"),false))") is True

def trial_write(db,staged,payment):
    e={"receipt":staged["receipt"],"payment":payment,"store":APP_SHOP_ID,
       "request":staged["request_id"],"digest":staged["event_digest"],"event":staged["event_timestamp"]}
    raw=json.dumps(e,ensure_ascii=False,allow_nan=False,separators=(",",":")).encode()
    if not 0<len(raw)<=1048576:raise ValueError("trial_payload")
    payload=base64.b64encode(raw).decode("ascii")
    script=("SELECT ("+ADMISSION_LOG_SAFE+") AS safe\n"
       "\\gset\n\\if :safe\n"
       "WITH v AS (SELECT convert_from(decode($1::text,'base64'),'UTF8')::jsonb AS p) "
       "SELECT pitacco_private.food99_admit_operational_trial((p->>'store')::uuid,(p->>'request')::uuid,p->>'digest',(p->>'event')::bigint,p->'receipt',p->'payment') FROM v\n"
       "\\bind '"+payload+"'\n\\g\n\\else\nSELECT jsonb_build_object('status','logging_blocked');\n\\endif\n")
    return db._execute(script,private_admission=True)

def candidate(row,first,second,*,now):
    staged=prepare_operational_receipt(row,first,second,now=now)
    r=staged["receipt"];mode=r["logistics"]
    if r["provider_status"]!=100 or mode not in ("loja","marketplace"):
        raise ValueError("trial_new_only")
    if mode=="loja" and (not r.get("address") or not r.get("provider_dispatch")):
        raise ValueError("trial_address")
    a={"store_id":APP_SHOP_ID,"provider_order_id":exact_id(row["order_id"]),
       "request_id":staged["request_id"],"event_digest":staged["event_digest"]}
    payment=operational_payment(a,row,first,second,now=now)
    # Ensure ordinary formats required by final accounting are present for
    # the first test; do not post, compute commission or fake terminal status.
    e=reconciliation_evidence(a,row,first,second,now=now)
    amounts=e["amounts_cents"];fees=e["fees_cents"]
    keys=("order_price","items_discount","delivery_discount","refund_price")
    if any(amounts[k] is None for k in keys) or amounts["refund_price"]!=0:
        raise ValueError("trial_final_fields")
    if not 0<=amounts["items_discount"]<=amounts["order_price"] or amounts["order_price"]<=0:
        raise ValueError("trial_product")
    groups=[[item(x) for x in field(d,d.get("order_info",{}),"order_items")] for d in
        (decode_event(row["payload"])["data"],first["data"],second["data"])]
    if groups[0]!=groups[1] or groups[1]!=groups[2] or sum(x["total_cents"] for x in groups[2])!=amounts["order_price"]:
        raise ValueError("trial_items")
    if any(fees[k] not in (None,0) for k in ("small_order_price","total_tip_money","meal_top_up_price")):
        raise ValueError("trial_extra_fees")
    if any(amounts[k] not in (None,0) for k in ("meal_top_up_price","in_sale_refund_to_c_fee")):
        raise ValueError("trial_extra_amounts")
    if mode=="loja":
        if any(amounts[k] is None for k in ("real_pay_price","delivery_price")) or fees["service_price"] is None:
            raise ValueError("trial_own_total")
        if amounts["real_pay_price"]!=amounts["order_price"]-amounts["items_discount"]+amounts["delivery_price"]+fees["service_price"]:
            raise ValueError("trial_own_amount")
        p=payment["payment_patch"]
        if p["payment_online"] is False and round(p["amount_to_collect"]*100)!=amounts["real_pay_price"]:
            raise ValueError("trial_cash_total")
    elif amounts["store_charged_delivery_price"] is None:
        raise ValueError("trial_native_freight")
    return staged,payment

def process_trial(row,reader,db,legacy,*,enabled=False,now=time.time,write=trial_write,window=trial_window):
    if enabled is not True or db.admission_enabled() is not True:return {"status":"disabled"}
    oid=exact_id(row["order_id"])
    if db.admitted(oid,request_id(oid)) is True:return {"status":"duplicate"}
    def normal():
        return legacy(row,reader,db.admit,enabled=True,now=now,recover_accepted=True)
    if not window(db):return normal()
    try:
        first=reader.detail(oid);second=reader.detail(oid)
        staged,payment=candidate(row,first,second,now=int(now()))
    except ValueError:
        return normal()
    except RuntimeError:
        return {"status":"retry"}
    try:
        result=write(db,staged,payment)
    except (RuntimeError,ValueError):
        return {"status":"retry"}
    if isinstance(result,dict):
        if result.get("status") in ("admitted","duplicate"):return {"status":result["status"]}
        if result.get("status")=="closed":return normal()
    return {"status":"retry"}
