-- Compact read-only fingerprint: no customer data, secrets, tokens, or SQL bodies.
with f as (
 select n.nspname||'.'||p.proname||'('||pg_get_function_identity_arguments(p.oid)||')' as signature,
 md5(pg_get_functiondef(p.oid)) as digest,
 case when p.proname like 'food99_%' then '99food' when p.proname like 'pitacco_ifood_%' then 'ifood' else 'shared' end as area
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
 where p.prokind='f' and n.nspname in ('public','pitacco_private')
 and (p.proname like 'food99_%' or p.proname like 'pitacco_ifood_%' or p.proname in ('reprint_order','assign_delivery_batch','courier_queue_channel_eligible','commission_product_base_by_source','pitacco_driver_return_to_queue','pitacco_own_return_confirm_compact','pitacco_own_return_action'))
), t as (
 select n.nspname||'.'||c.relname||'.'||t.tgname as signature,md5(pg_get_triggerdef(t.oid)||t.tgenabled::text) as digest
 from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace n on n.oid=c.relnamespace
 where not t.tgisinternal and n.nspname in ('public','pitacco_private') and (c.relname in ('orders','deliveries','print_jobs','own_delivery_returns') or c.relname like 'food99_%')
)
select jsonb_build_object(
 'server',current_setting('server_version'),
 'multilojas_installed',to_regclass('pitacco_private.marketplace_connections_v2') is not null,
 'functions',(select jsonb_object_agg(area,jsonb_build_object('count',n,'hash',digest)) from (select area,count(*) n,md5(string_agg(signature||':'||digest,';' order by signature)) digest from f group by area) a),
 'critical',(select jsonb_object_agg(signature,digest) from f where split_part(split_part(signature,'(',1),'.',2) in ('pitacco_ifood_complete','pitacco_ifood_central_request','pitacco_ifood_central_approve','food99_production_admit','food99_native_financial_basis','food99_production_enqueue','food99_production_reserve','food99_production_can_send','food99_production_reconcile_cancel','food99_prod_own_eligible','food99_prod_guard_assignment','food99_prod_own_commit_code','food99_production_record_partner','reprint_order','courier_queue_channel_eligible','pitacco_own_return_confirm_compact')),
 'triggers',(select jsonb_build_object('count',count(*),'hash',md5(string_agg(signature||':'||digest,';' order by signature))) from t),
 'finance_expression_indexes',(select count(*) from pg_indexes where schemaname in ('public','pitacco_private') and (indexdef like '%commission_product_base_by_source%' or indexdef like '%food99_native_financial_basis%'))
) as inventory;
