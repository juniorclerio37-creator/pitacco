-- Read-only capture of differing routine definitions, for local operator review.
-- Contains source code, not order/customer rows. Source may contain sensitive
-- constants: do NOT publish or send unreviewed. Run only on trusted host.
begin read only;
set local statement_timeout='15s';
select format('-- %s | owner=%s | ACL=%s | MD5=%s',p.oid::regprocedure,pg_get_userbyid(p.proowner),coalesce(p.proacl::text,'default'),md5(pg_get_functiondef(p.oid)))||chr(10)||pg_get_functiondef(p.oid)||';'||chr(10)
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where p.prokind='f' and n.nspname||'.'||p.proname in ('pitacco_private.food99_production_reserve',
 'public.reprint_order',
 'pitacco_private.food99_production_can_send',
 'public.pitacco_ifood_complete',
 'pitacco_private.food99_prod_own_eligible',
 'pitacco_private.food99_production_enqueue',
 'pitacco_private.food99_production_reconcile_cancel',
 'pitacco_private.food99_prod_own_commit_code',
 'pitacco_private.food99_production_admit',
 'pitacco_private.food99_production_record_partner',
 'pitacco_private.food99_prod_guard_assignment')
order by n.nspname,p.proname,pg_get_function_identity_arguments(p.oid);
select format('-- TRIGGER %s.%s.%s enabled=%s',n.nspname,c.relname,t.tgname,t.tgenabled)||chr(10)||pg_get_triggerdef(t.oid)||';'
from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace n on n.oid=c.relnamespace
where not t.tgisinternal and n.nspname in ('public','pitacco_private')
and (c.relname in ('orders','deliveries','print_jobs','own_delivery_returns') or c.relname like 'food99_%')
order by n.nspname,c.relname,t.tgname;
rollback;
