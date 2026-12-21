#!/usr/bin/env bash
# Single read-only production preflight for the unified delivery package.
# Does not restart units, enable pilots, print credentials, or change orders.
set -euo pipefail
export LC_ALL=C
echo '=== UNIFIED_PREFLIGHT_V1 ==='
for unit in $(systemctl list-unit-files --no-legend 'pitacco-99food-production-*' 2>/dev/null | awk '$1 ~ /\.(service|timer)$/ {print $1}'); do
  printf '%s %s\n' "$unit" "$(systemctl is-active "$unit" 2>/dev/null || true)"
done
cd /opt/pitacco-99food-production/v4
echo '=== ACTIVE_FILE_FINGERPRINTS ==='
for name in admission_worker.py intake_worker.py database_adapter.py project_order.py pitacco_receipt.py platform_receipt.py platform_financial.py action_worker.py logistics_worker.py courier_api.py review_recovery_host.py recover_verified_orders.py direct_intake.py operational_database.py finance_reconciliation.py; do
  if test -f "$name"; then sha256sum "$name"; else printf '%s MISSING\n' "$name"; fi
done
echo '=== DATABASE_CAPABILITIES ==='
docker exec -i supabase-db psql -X -qAt -U postgres -d postgres -v ON_ERROR_STOP=1 <<'SQL'
BEGIN READ ONLY;
SET LOCAL statement_timeout='8s';
SELECT jsonb_build_object(
 'legacy_admission',to_regprocedure('pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb)') is not null,
 'direct_admission',to_regprocedure('pitacco_private.food99_production_admit_operational(uuid,uuid,text,bigint,jsonb)') is not null,
 'finance_journal',to_regclass('pitacco_private.food99_operational_finance') is not null,
 'store_arrival',to_regprocedure('public.pitacco_driver_store_arrive(uuid)') is not null,
 'merchant_banner',to_regprocedure('public.pitacco_merchant_courier_store_arrivals(uuid)') is not null,
 'driver_contact',to_regprocedure('public.pitacco_driver_order_detail(uuid)') is not null,
 'capacity_dispatch',coalesce(strpos(pg_get_functiondef(to_regprocedure('public.dg_assign_route(uuid,uuid,boolean,boolean)')),'Entregador indisponível ou limite simultâneo atingido')>0,false),
 'gross_nullable',(SELECT is_nullable FROM information_schema.columns WHERE table_schema='public' AND table_name='orders' AND column_name='gross'),
 'fees_default',(SELECT column_default FROM information_schema.columns WHERE table_schema='public' AND table_name='orders' AND column_name='fees')
);
SELECT jsonb_build_object('orders_24h',count(*),'pending',count(*) FILTER(WHERE status='pending'),
 'accepted',count(*) FILTER(WHERE status='accepted'),'cancelled',count(*) FILTER(WHERE status='cancelled'),
 'payment_review',count(*) FILTER(WHERE receipt->'provider_payment_review'='true'::jsonb),
 'unknown_gross',count(*) FILTER(WHERE gross IS NULL),
 'virtual_contact_present',count(*) FILTER(WHERE nullif(receipt->>'customer_virtual_phone','') IS NOT NULL),
 'real_contact_present',count(*) FILTER(WHERE nullif(receipt->>'customer_phone','') IS NOT NULL OR nullif(receipt->>'customerPhone','') IS NOT NULL))
 FROM public.orders WHERE source='99food' AND created_at>=now()-interval '24 hours';
SELECT jsonb_build_object('enabled_pilots',count(*) FILTER(WHERE enabled),
 'operational_enabled',count(*) FILTER(WHERE to_jsonb(p)->'operational_admission_enabled'='true'::jsonb))
 FROM pitacco_private.food99_production_pilot p;
ROLLBACK;
SQL
echo '=== WEBHOOK_INBOX_24H ==='
python3 - <<'PY'
import sqlite3,time,json
from pathlib import Path
p=Path('/var/lib/pitacco-99food-production/inbox/production-inbox-encrypted.sqlite3')
with sqlite3.connect(p.as_uri()+'?mode=ro',uri=True,timeout=2) as c:
 rows=c.execute("SELECT state,count(*) FROM production_inbox WHERE event_type='orderNew' AND received_at>=? GROUP BY state",(int(time.time())-86400,)).fetchall()
 print(json.dumps(dict(rows),sort_keys=True))
PY
echo 'UNIFIED_PREFLIGHT_OK'
