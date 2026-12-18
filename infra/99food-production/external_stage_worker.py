"""Reconcile official acceptance/ready stages without any provider mutation."""
import argparse
import fcntl
import time
from database_adapter import Database, uid
from provider_reader import ProductionReader
from token_reader import read_token
from project_order import project
from verify_event import exact_id

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("numbers",nargs="*",choices=None)
    args=parser.parse_args()
    if any(not n.isascii() or not n.isdigit() or len(n)>12 for n in args.numbers):
        raise ValueError("invalid_target")
    db=Database()
    reader=ProductionReader(read_token)
    filter_sql=(" AND o.receipt->>'external_order_number' IN ("+
                ",".join("'"+n+"'" for n in args.numbers)+")") if args.numbers else " AND o.created_at>=now()-interval '15 minutes'"
    rows=db.query("""SELECT coalesce(jsonb_agg(row_to_json(q)), '[]'::jsonb)
FROM (SELECT o.receipt->>'external_order_number' AS pedido,
 o.receipt->>'external_order_id' AS external,o.request_id AS request,
 o.receipt->>'logistics' AS logistics
 FROM public.orders o JOIN pitacco_private.food99_production_admissions a
 ON a.order_id=o.id AND a.store_id=o.store_id AND a.request_id=o.request_id
 AND a.provider_order_id=o.receipt->>'external_order_id'
 WHERE o.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'
 AND o.source='99food' AND o.receipt->>'environment'='production'
 AND ((o.status='pending' AND o.preparation_status='preparing' AND o.receipt->'provider_status'='100'::jsonb)
 OR (o.status='accepted' AND o.preparation_status='preparing'
 AND o.receipt->>'logistics'='marketplace' AND o.receipt->'provider_status'='200'::jsonb
 AND EXISTS(SELECT 1 FROM pitacco_private.food99_production_actions j WHERE j.order_id=o.id AND j.action='ready' AND j.state='queued')))
 """+filter_sql+" ORDER BY o.created_at DESC LIMIT 4) q")
    for row in rows:
        try:
            oid=exact_id(row["external"])
            start=time.time()
            p=project(reader.detail(oid),oid)
            observed=time.time()
            if observed-start>25 or str(p["order_index"])!=row["pedido"] or p["logistics"]!=row["logistics"]:
                print(row["pedido"],"ESCOPO_REVIEW",flush=True)
                continue
            status=p["provider_status"]
            if status not in (200,400,500):
                print(row["pedido"],"OFICIAL",status,flush=True)
                continue
            # Official GETs do not hold the sender lock. Take it only for
            # the short database transition, and yield to live acceptance.
            with open("/run/lock/pitacco-99food-production-actions.lock","a") as lock:
                try:
                    fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
                except BlockingIOError:
                    print(row["pedido"],"ACEITE_EM_ANDAMENTO",flush=True)
                    continue
                result=db.query("SELECT to_jsonb(pitacco_private.food99_reconcile_external_stage('"+oid+"',"+uid(row["request"])+","+str(status)+","+str(int(observed))+"))")
            print(row["pedido"],"OFICIAL",status,"RECONCILIACAO",result,flush=True)
        except Exception as exc:
            print(row["pedido"],type(exc).__name__,flush=True)

if __name__=="__main__":
    main()
