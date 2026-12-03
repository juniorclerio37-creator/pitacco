-- Execute only as the VPS database operator, in psql, from a verified checkout.
-- Default is a transactional rehearsal; explicitly set apply=1 only after
-- an isolated restored backup, approved CI and review of this exact revision.
\set ON_ERROR_STOP on
\if :{?apply}
\else
 \set apply 0
\endif
begin isolation level repeatable read;
set local lock_timeout='3s';
set local statement_timeout='60s';
select pg_advisory_xact_lock(hashtextextended('pitacco-commercial-closing-v1',0));
-- Compare the internal canonical calculations directly. The public notice RPC
-- requires an authenticated store session; the operator has no such session.
-- No identity simulation, changed grants, billing run, rate changes or invoice writes.
create temporary table flex_before on commit drop as
select s.id as store_id,jsonb_build_object('preview',pitacco_private.commercial_amount_calculate(s.id,null),'gate',pitacco_private.control_store_order_gate(s.id)) as snapshot
from public.stores s
where exists(select 1 from pitacco_private.commercial_contracts c where c.store_id=s.id);
create temporary table flex_invoice_before on commit drop as
select id,to_jsonb(i) as value from pitacco_private.commercial_invoices i;
create temporary table flex_contract_before on commit drop as
select id,to_jsonb(c) as value from pitacco_private.commercial_contracts c;
create temporary table flex_catalog_before on commit drop as
select v.revision,v.plans from public.pitacco_plan_catalog_signal s
join pitacco_private.plan_catalog_versions v on v.revision=s.revision where s.singleton;
\ir flex-rate-history.sql
do $verify$
begin
 if exists(select 1 from pg_temp.flex_before b where jsonb_build_object('preview',pitacco_private.commercial_amount_calculate(b.store_id,null),'gate',pitacco_private.control_store_order_gate(b.store_id)) is distinct from b.snapshot) then
  raise exception 'Existing preview or commercial gate changed; abort deployment';
 end if;
 if exists(select 1 from pg_temp.flex_invoice_before b full join pitacco_private.commercial_invoices i on b.id=i.id where b.value is distinct from to_jsonb(i)) then
  raise exception 'Existing invoice changed; abort deployment';
 end if;
 if exists(select 1 from pg_temp.flex_contract_before b full join pitacco_private.commercial_contracts c on b.id=c.id where b.value is distinct from to_jsonb(c)) then
  raise exception 'Contract terms changed; abort deployment';
 end if;
 if exists(select 1 from pg_temp.flex_catalog_before b where public.pitacco_public_plan_offer() is distinct from jsonb_build_object('terms_version',b.revision,'plans',b.plans)) then
  raise exception 'Original public offer changed; abort deployment';
 end if;
 if exists(select 1 from pitacco_private.flex_rate_history) then raise exception 'Unexpected rate changes';end if;
 if has_table_privilege('anon','pitacco_private.flex_rate_history','select') or has_table_privilege('authenticated','pitacco_private.flex_rate_history','select') or has_function_privilege('anon','public.pitacco_owner_schedule_flex_rate(uuid,integer,bigint,text)','execute') or has_function_privilege('authenticated','pitacco_private.schedule_flex_rate(uuid,integer,text)','execute') then
  raise exception 'Unexpected grant; abort deployment';
 end if;
 if not has_function_privilege('anon','public.pitacco_public_plan_offer()','execute') then raise exception 'Public offer unavailable';end if;
end $verify$;
select count(*) as verified_store_snapshots from pg_temp.flex_before;
select count(*) as preserved_invoices from pg_temp.flex_invoice_before;
select count(*) as preserved_contracts from pg_temp.flex_contract_before;
select 'PASS: no commercial change, no rate change, no invoice mutation' as verification;
\if :apply
 commit;
\else
 rollback;
\endif
