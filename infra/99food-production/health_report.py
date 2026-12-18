"""Read-only production diagnostic; counts and ages, never customer data or GPS coordinates."""
import json
import sqlite3
from pathlib import Path
from database_adapter import Database

def main():
    path=Path("/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3")
    with sqlite3.connect(path.as_uri()+"?mode=ro",uri=True) as conn:
        inbox=[{"event":e,"state":s,"count":n,"oldest_seconds":a} for e,s,n,a in conn.execute(
            "SELECT event_type,state,count(*),max(0,strftime('%s','now')-min(received_at)) FROM production_inbox WHERE state<>'done' GROUP BY event_type,state")]
    db=Database()
    report=db.query("""SELECT jsonb_build_object(
      'pilot', (SELECT to_jsonb(p)-'store_id'-'cutover_at' FROM pitacco_private.food99_production_pilot p WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9'),
      'actions', (SELECT coalesce(jsonb_object_agg(state,n),'{}'::jsonb) FROM (SELECT state,count(*) n FROM pitacco_private.food99_production_actions WHERE store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9' AND created_at>now()-interval '24 hours' GROUP BY state) x),
      'active_own_gps', (SELECT coalesce(jsonb_agg(jsonb_build_object('pedido',o.receipt->>'external_order_number','gps_seconds',extract(epoch from now()-p.observed_at)::integer,'last_ack_seconds',extract(epoch from now()-(SELECT max(j.resolved_at) FROM pitacco_private.food99_production_own_journal j WHERE j.order_id=o.id AND j.delivery_id=d.id AND j.courier_id=d.courier_id AND j.action='track' AND j.state='committed' AND j.provider_errno=0))::integer)),'[]'::jsonb) FROM public.deliveries d JOIN public.orders o ON o.id=d.order_id AND o.store_id=d.store_id LEFT JOIN public.courier_positions p ON p.courier_id=d.courier_id WHERE d.store_id='8732707e-e0e4-47af-b930-3e7d2d9042b9' AND d.source='99food' AND d.logistics_provider='loja' AND d.status='retirada'),
      'print', (SELECT coalesce(jsonb_object_agg(state,n),'{}'::jsonb) FROM (SELECT state,count(*) n FROM pitacco_private.food99_async_print_attempts GROUP BY state) q)
    )""")
    print(json.dumps({"inbox":inbox,**report},ensure_ascii=False,indent=2))
if __name__=="__main__":
    try:main()
    except Exception:raise SystemExit("99FOOD_HEALTH_REPORT_UNAVAILABLE") from None
