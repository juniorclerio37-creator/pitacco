-- Read-only source audit, for local operator review before sharing.
-- No rows from orders, auth, storage, credentials or provider tokens.
-- Definitions can contain hard-coded sensitive constants; review the file.
begin read only;
set local statement_timeout='20s';
-- All routines that were missing from the initial CI fingerprint, plus
-- their operational callers and trigger dependencies. Do not execute export.
select format('-- %s | owner=%s | ACL=%s | MD5=%s',p.oid::regprocedure,pg_get_userbyid(p.proowner),coalesce(p.proacl::text,'default'),md5(pg_get_functiondef(p.oid)))||chr(10)||pg_get_functiondef(p.oid)||';'||chr(10)
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where p.prokind='f' and n.nspname in ('public','pitacco_private')
and (
 p.proname like 'food99_%'
 or p.proname like 'pitacco_99food_%'
 or p.proname in ('commission_product_base','commission_product_base_by_source','courier_payment_details','assign_delivery_batch','auto_assign_delivery','dg_assign_route','pitacco_driver_depart_group','pitacco_driver_collect','pitacco_own_return_action','pitacco_own_return_confirm_compact')
 or exists(select 1 from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace cn on cn.oid=c.relnamespace
   where t.tgfoid=p.oid and not t.tgisinternal and cn.nspname in ('public','pitacco_private')
   and (c.relname in ('orders','deliveries','print_jobs','delivery_batches','own_delivery_returns') or c.relname like 'food99_%'))
)
order by n.nspname,p.proname,pg_get_function_identity_arguments(p.oid);
-- Column metadata only, needed to reproduce new operational guards in a clone.
select format('-- COLUMN %I.%I.%I %s %s',n.nspname,c.relname,a.attname,format_type(a.atttypid,a.atttypmod),case when a.attnotnull then 'NOT NULL' else 'NULLABLE' end)
from pg_attribute a join pg_class c on c.oid=a.attrelid join pg_namespace n on n.oid=c.relnamespace
where a.attnum>0 and not a.attisdropped and n.nspname in ('public','pitacco_private')
and (c.relname like 'food99_%' or c.relname in ('orders','deliveries','delivery_batches','print_jobs','own_delivery_returns'))
order by n.nspname,c.relname,a.attnum;
rollback;
