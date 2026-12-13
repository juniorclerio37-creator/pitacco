"""Operator-only fee recovery and explicit off-app order evidence. No POST."""
import hashlib
import sqlite3
import time
from pathlib import Path
from database_adapter import Database, uid
from provider_reader import ProductionReader
from token_reader import read_token
from project_order import project
from verify_event import exact_id, decode_event
from inbox import Inbox
from event_codec import host_codec

STORE="8732707e-e0e4-47af-b930-3e7d2d9042b9"
TARGETS={"542013","542014"}

def money(c):
    return "indisponivel" if c is None else "%.2f"%(c/100)

def main():
    db=Database()
    reader=ProductionReader(read_token)
    rows=db.query("""SELECT coalesce(jsonb_agg(row_to_json(q)), '[]'::jsonb)
FROM (
 SELECT o.receipt->>'external_order_number' AS pedido,
 o.receipt->>'external_order_id' AS external,
 d.id AS delivery, d.status AS estado
 FROM public.orders o LEFT JOIN public.deliveries d
 ON d.order_id=o.id AND d.store_id=o.store_id
 WHERE o.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'
 AND o.source='99food' AND o.receipt->>'environment'='production'
 AND ((o.receipt->>'logistics'='loja' AND d.status<>'cancelada'
 AND o.created_at>=now()-interval '2 days')
 OR o.receipt->>'external_order_number' IN ('542013','542014'))
 ORDER BY o.created_at DESC
) q""")
    missing=TARGETS-{r["pedido"] for r in rows}
    if missing:
        try:
            directory=Path("/var/lib/pitacco-99food-production/inbox")
            inbox=Inbox(directory,codec=host_codec())
            with sqlite3.connect((directory/"production-inbox-encrypted.sqlite3").as_uri()+"?mode=ro",uri=True) as conn:
                ids=conn.execute("SELECT order_id,max(received_at) FROM production_inbox WHERE event_type='orderNew' GROUP BY order_id ORDER BY max(received_at) DESC LIMIT 1000").fetchall()
            matches={}
            for oid,_ in ids:
                row=inbox.original_native_event(oid,"orderNew")
                if not row: continue
                data=decode_event(row["payload"])["data"]
                number=str(data.get("order_index") or (data.get("order_info") or {}).get("order_index") or "")
                if number not in missing:continue
                if hashlib.sha256(row["payload"]).hexdigest()!=row["body_sha256"]:continue
                matches.setdefault(number,set()).add(exact_id(oid))
            for number in sorted(missing):
                ids=matches.get(number,set())
                if len(ids)==1:
                    rows.append({"pedido":number,"external":next(iter(ids)),"delivery":None,"estado":None})
                else:
                    print(number,"EVENTO_NAO_LOCALIZADO_OU_AMBIGUO",flush=True)
        except Exception as exc:
            print("BUSCA_INBOX",type(exc).__name__,flush=True)
    for row in rows:
        number=row["pedido"]
        try:
            oid=exact_id(row["external"])
            started=time.time()
            p=project(reader.detail(oid),oid)
            stamp=time.time()
            if stamp-started>25 or str(p["order_index"])!=number:
                print(number,"ESCOPO_OU_LEITURA_VENCIDA",flush=True);continue
            a=p["price_cents"]
            net,discount=a["delivery_price"],a["delivery_discount"]
            fee=None if net is None or discount is None else net+discount
            print(number,"STATUS",p["provider_status"],"MODO",p["mode"],
                  "FRETE_CLIENTE",money(net),"DESCONTO",money(discount),
                  "FRETE_ANTES_DESCONTO",money(fee),flush=True)
            if p["mode"]=="own" and row["delivery"] and fee is not None and p["provider_status"] in (100,200,400,500,600):
                result=db.query("SELECT to_jsonb(pitacco_private.food99_recover_courier_fee("
                    +uid(row["delivery"])+",'"+oid+"',"+str(net)+","+str(discount)+","
                    +str(p["provider_status"])+","+str(int(stamp))+"))")
                print(number,"TAXA",result,flush=True)
            elif number in TARGETS:
                print(number,"ACERTO_ENTREGA_FORA_APP_PENDENTE",flush=True)
        except Exception as exc:
            print(number,"ERRO",type(exc).__name__,flush=True)

if __name__=="__main__":main()
