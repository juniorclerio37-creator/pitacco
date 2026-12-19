-- Read-only preflight against the actual self-hosted schema.
-- No customer records, credentials, webhook payloads or function mutations.
begin read only;
select 'ORDER_CONSTRAINT' as section,conname as name,pg_get_constraintdef(oid) as definition
from pg_constraint where conrelid='public.orders'::regclass order by conname;
select 'ORDER_DEFAULT' as section,column_name,is_nullable,column_default
from information_schema.columns where table_schema='public' and table_name='orders'
and column_name in ('gross','fees','status','preparation_status');
select 'ACTIVE_ADMISSION' as section,pg_get_functiondef(p.oid) as definition
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='pitacco_private' and p.proname='food99_production_admit';
select 'FINANCE_DEPENDENCY' as section,n.nspname||'.'||p.proname as name,
pg_get_function_identity_arguments(p.oid) as arguments
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname in ('public','pitacco_private') and p.prokind='f'
and (p.proname ~ '^(food99|commission|courier_payment|capture_flex|enforce_commercial|fanout_device_print)'
or (p.prosrc ~* '(gross|\\mfees\\M)' and p.prosrc ~* '(orders|new\\.gross|old\\.gross)'))
order by 2,3;
select '99FOOD_RECEIPTS' as section,count(*) as total,
count(*) filter(where receipt->'provider_payment_review'='true'::jsonb) as payment_review,
count(*) filter(where receipt->>'provider_finance_state'='unreconciled') as unreconciled
from public.orders where source='99food' and created_at>=now()-interval '24 hours';
rollback;
