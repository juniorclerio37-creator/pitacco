-- #399: production diagnostic ONLY. Does not change orders, configuration,
-- functions, grants or provider state. No customer records or credentials.
begin read only;
set local statement_timeout='15s';
select current_database() as database, current_setting('server_version') as version;
select n.nspname as schema,p.proname as function_name,
 pg_get_function_identity_arguments(p.oid) as arguments,
 pg_get_function_result(p.oid) as result,
 p.prosecdef as security_definer
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where (n.nspname='public' and p.proname in
 ('pitacco_driver_collect','pitacco_driver_depart','pitacco_driver_depart_single',
 'pitacco_driver_store_arrive','pitacco_driver_store_arrival_snapshot',
 'dg_assign_route','auto_assign_delivery','assign_delivery_batch'))
 or (n.nspname='pitacco_private' and p.proname in ('group_auto_one','group_auto_tick'))
order by n.nspname,p.proname,arguments;
-- Exact implementations required to reproduce the missing CI dependency.
-- Review locally before sharing; do not send credentials or unrelated dumps.
select pg_get_functiondef(p.oid) as definition
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname in ('pitacco_driver_collect','pitacco_driver_depart')
and p.prokind='f'
order by p.proname,pg_get_function_identity_arguments(p.oid);
select t.tgname,pg_get_triggerdef(t.oid) as trigger_definition
from pg_trigger t where t.tgrelid='public.deliveries'::regclass and not t.tgisinternal
order by t.tgname;
rollback;
