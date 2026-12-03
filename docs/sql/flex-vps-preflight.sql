-- Read-only preflight for the actual VPS database, not the legacy hosted project.
-- Use psql with ON_ERROR_STOP. Does not issue invoices, call gateways, or print secrets.
begin read only;
select current_database() as database_name, current_setting('server_version') as postgres_version,
 now() at time zone 'America/Sao_Paulo' as local_time;
do $preflight$
begin
 if to_regclass('pitacco_private.commercial_contracts') is null
 or to_regclass('pitacco_private.commercial_invoices') is null
 or to_regclass('pitacco_private.commercial_closings') is null
 or to_regprocedure('pitacco_private.commission_product_base(jsonb)') is null
 or to_regprocedure('pitacco_private.commercial_amount_calculate(uuid,date)') is null
 or to_regprocedure('pitacco_private.refresh_flex_commission_closings()') is null
 or to_regprocedure('public.pitacco_commercial_amount_preview(uuid,date)') is null
 then raise exception 'Dependências comerciais ausentes. Não aplique a migração isoladamente.';end if;
 if not exists(select 1 from information_schema.columns where table_schema='pitacco_private' and table_name='commercial_contracts' and column_name='valid_from_at')
 or not exists(select 1 from information_schema.columns where table_schema='pitacco_private' and table_name='commercial_contracts' and column_name='valid_until_at')
 then raise exception 'Vigência exata ausente. Confira a cadeia de migrações.';end if;
end $preflight$;
select to_regprocedure('pitacco_private.commission_product_base_by_source(text,jsonb)') is not null as correction_present,
 to_regclass('pitacco_private.flex_commission_legacy_periods') is not null as historical_periods_present,
 position('commission_product_base_by_source' in pg_get_functiondef('pitacco_private.commercial_amount_calculate(uuid,date)'::regprocedure))>0 as preview_patched,
 position('commission_product_base_by_source' in pg_get_functiondef('pitacco_private.refresh_flex_commission_closings()'::regprocedure))>0 as closing_patched;
select tablename,exists(select 1 from pg_publication_tables p where p.pubname='supabase_realtime' and p.schemaname='public' and p.tablename=t.tablename) as realtime_published
from (values('orders'),('deliveries')) t(tablename);
select s.name,c.plan_code,c.revision,c.valid_from_at,c.valid_until_at,
 c.terms->>'commission_basis_points' as basis_points,c.terms->>'commission_scope' as commission_scope
from public.stores s join pitacco_private.commercial_contracts c on c.store_id=s.id
where s.name='Açaí do Linho' and c.effective_from<=(now() at time zone 'America/Sao_Paulo')::date
and (c.valid_from_at is null or c.valid_from_at<=now()) and (c.valid_until_at is null or c.valid_until_at>now());
with targets as (select s.id from public.stores s where s.name='Açaí do Linho'),
 previews as (select pitacco_private.commercial_amount_calculate(t.id,null) as v from targets t)
select v->>'status' as state,v->>'period_start' as period_start,v->>'period_end_exclusive' as period_end_exclusive,
 v->>'commission_basis_points' as basis_points,v->>'base_cents' as base_cents,v->>'commission_cents' as commission_cents,
 v->>'eligible_orders' as eligible_orders,v->>'unfinished_orders' as unfinished_orders,v->>'unresolved_orders' as unresolved_orders,
 v->>'due_at' as due_at,v->>'grace_until' as grace_until from previews;
select i.period_end,i.amount_cents,exists(select 1 from pitacco_private.commercial_manual_payments p where p.invoice_id=i.id) as paid
from pitacco_private.commercial_invoices i join pitacco_private.commercial_contracts c on c.id=i.contract_id
join public.stores s on s.id=c.store_id where s.name='Açaí do Linho' and i.kind='commission'
order by i.period_end desc limit 8;
rollback;
