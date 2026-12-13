"""Read-only production diagnostic. Print counts, status codes and field names
only. Never print provider IDs, raw events, coordinates, names or phone values.
"""
import json
import re
import sqlite3
import time
from collections import Counter
from pathlib import Path
from database_adapter import Database
from event_codec import host_codec
from project_order import project,request_id
from provider_reader import ProductionReader
from token_renewal_host import mutation_token
from verify_event import exact_id,decode_event,APP_SHOP_ID

PATH=Path("/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3")
TARGETS={"542004","542005","542006"}
SAFE_KEY=re.compile(r"^[a-zA-Z_][a-zA-Z_0-9]{0,63}$")
RELATED=re.compile(r"courier|driver|rider|delivery|deliverer|logistic|vehicle|transport|plate|tracking|coordinate|pickup|eta",re.I)

def schema(obj, prefix="", depth=0, related=False):
    out={}
    if not isinstance(obj,dict) or depth>6:return out
    for key,value in obj.items():
        if not isinstance(key,str) or not SAFE_KEY.fullmatch(key):continue
        name=prefix+"."+key if prefix else key
        branch=bool(RELATED.search(key))
        if related or branch:out[name]=type(value).__name__
        if isinstance(value,dict) and (related or branch or key in ("data","order_info","orderInfo")):
            out.update(schema(value,name,depth+1,related or branch))
    return out

def main():
    db=Database()
    print("SINCRONIZACAO_ATIVA",db.partner_enabled())
    cutoff=db.query("SELECT to_jsonb(floor(extract(epoch from cutover_at))::bigint) FROM pitacco_private.food99_production_pilot WHERE store_id='"+APP_SHOP_ID+"'::uuid")
    assert type(cutoff) is int
    with sqlite3.connect(PATH.as_uri()+"?mode=ro",uri=True,timeout=5) as conn:
        conn.row_factory=sqlite3.Row
        counts=conn.execute("SELECT event_type,state,count(*) n FROM production_inbox WHERE event_type IN ('deliveryStatus','orderFinish','orderNew','orderCancel') GROUP BY event_type,state").fetchall()
        print("FILA",json.dumps([dict(x) for x in counts]))
        rows=conn.execute("SELECT order_id,min(provider_timestamp) first_ts,count(*) n FROM production_inbox WHERE state='pending' AND event_type IN ('deliveryStatus','orderFinish') GROUP BY order_id ORDER BY first_ts LIMIT 100").fetchall()
        counters=Counter()
        for row in rows:
            oid=exact_id(row["order_id"])
            if db.admitted(oid,request_id(oid)):
                counters["admitidos"]+=row["n"];continue
            new=conn.execute("SELECT state FROM production_inbox WHERE order_id=? AND event_type='orderNew' ORDER BY received_at DESC LIMIT 1",(oid,)).fetchone()
            kind=("anterior_ativacao" if row["first_ts"]<cutoff else
                  "sem_orderNew" if new is None else "orderNew_"+new["state"])
            counters[kind]+=row["n"]
        print("VINCULOS_PENDENTES_AMOSTRA",json.dumps(dict(counters)))
        targets=db.query("SELECT coalesce(jsonb_agg(jsonb_build_object('oid',a.provider_order_id,'rid',a.request_id,'number',o.receipt->>'external_order_number')),'[]'::jsonb) FROM public.orders o JOIN pitacco_private.food99_production_admissions a ON a.order_id=o.id AND a.store_id=o.store_id AND a.request_id=o.request_id WHERE o.store_id='"+APP_SHOP_ID+"'::uuid AND o.source='99food' AND o.receipt->>'environment'='production' AND o.receipt->>'logistics'='marketplace' AND o.receipt->>'external_order_number' IN ('542004','542005','542006')")
        codec=host_codec()
        with mutation_token() as token:
            reader=ProductionReader(lambda:token)
            for row in targets:
                number=row["number"]
                if number not in TARGETS:continue
                try:
                    oid=exact_id(row["oid"])
                    if row["rid"]!=request_id(oid) or not db.admitted(oid,row["rid"]):continue
                    event=conn.execute("SELECT payload,body_sha256 FROM production_inbox WHERE order_id=? AND event_type='deliveryStatus' ORDER BY provider_timestamp DESC,received_at DESC LIMIT 1",(oid,)).fetchone()
                    if event:
                        raw=codec.open(event["payload"],event["body_sha256"])
                        print(number,"CAMPOS_EVENTO",json.dumps(schema(decode_event(raw)),sort_keys=True))
                    detail=reader.detail(oid)
                    p=project(detail,oid)
                    if p["mode"]!="platform" or str(p["order_index"])!=number:continue
                    print(number,"STATUS_OFICIAL",p["provider_status"],"CAMPOS_API",json.dumps(schema(detail),sort_keys=True))
                except Exception as exc:
                    print(number,"DIAGNOSTICO_INDISPONIVEL",type(exc).__name__)
    print("DIAGNOSTICO_CONCLUIDO_SEM_ALTERACOES")

if __name__=="__main__":main()
