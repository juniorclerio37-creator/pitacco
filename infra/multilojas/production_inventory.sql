-- Read-only, no customer records, tokens, secrets, payloads or file contents.
-- Run locally on the VPS as operator, not through an exposed public RPC.
begin read only;
set local statement_timeout='15s';
set local lock_timeout='1s';
select 'SERVER' as section,current_setting('server_version') as version;
select 'MULTILOJAS_TABLES' as section, to_regclass('pitacco_private.marketplace_connections_v2') is not null as installed;
select 'BASELINE_FUNCTIONS' as section,n.nspname as schema,p.proname as function,
 pg_get_function_identity_arguments(p.oid) as arguments,md5(pg_get_functiondef(p.oid)) as definition_hash,
 p.prosecdef as security_definer,p.provolatile as volatility
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where p.prokind='f' and n.nspname in ('public','pitacco_private')
 and (p.proname like 'food99_%' or p.proname like 'pitacco_ifood_%'
 or p.proname like 'marketplace_%' or p.proname like 'courier_queue_%'
 or p.proname in ('reprint_order','assign_delivery_batch','dg_assign_route','commission_product_base_by_source',
 'pitacco_driver_return_to_queue','pitacco_driver_depart_group','pitacco_driver_collect',
 'pitacco_marketplace_print_logo_v2','pitacco_owner_marketplace_diagnostics_v2'))
 order by n.nspname,p.proname,arguments;
select 'INDEX_DEPENDENCIES' as section, schemaname,tablename,indexname,indexdef from pg_indexes
 where schemaname in ('public','pitacco_private') and (tablename in ('orders','deliveries','print_jobs') or tablename like 'food99_%')
 and (indexdef like '%commission_product_base_by_source%' or indexdef like '%food99_native_financial_basis%' or tablename like 'food99_%')
 order by schemaname,tablename,indexname;
select 'TRIGGERS' as section,n.nspname,c.relname,t.tgname,t.tgenabled,md5(pg_get_triggerdef(t.oid)) as definition_hash
 from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace n on n.oid=c.relnamespace
 where not t.tgisinternal and n.nspname in ('public','pitacco_private')
 and (c.relname in ('orders','deliveries','print_jobs','delivery_batches') or c.relname like 'food99_%') order by 2,3,4;
select 'IFOOD_ACCOUNT_COUNTS' as section, count(*) as connections,
 count(*) filter(where enabled) as enabled,count(*) filter(where test_only) as sandbox
 from pitacco_private.ifood_merchants;
select '99FOOD_JOURNAL_COUNTS' as section, state,count(*) from pitacco_private.food99_production_actions group by state order by state;
select '99FOOD_OWN_JOURNAL_COUNTS' as section,state,count(*) from pitacco_private.food99_production_own_journal group by state order by state;
rollback;
