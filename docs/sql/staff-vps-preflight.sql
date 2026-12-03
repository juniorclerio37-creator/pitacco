-- Read-only production inventory. No customer rows, credentials, or data writes.
\set ON_ERROR_STOP on
begin read only;
select current_setting('server_version') as postgres_version;
with required(label,ok) as (values
 ('auth sessions',to_regclass('auth.sessions') is not null),
 ('session expiration',exists(select 1 from information_schema.columns where table_schema='auth' and table_name='sessions' and column_name='not_after')),
 ('merchant authorization',to_regprocedure('public.is_store_manager(uuid)') is not null),
 ('orders',to_regclass('public.orders') is not null),
 ('store membership',to_regclass('public.store_members') is not null),
 ('Windows print queue',to_regclass('public.print_jobs') is not null),
 ('Windows device registry',to_regclass('public.print_devices') is not null),
 ('Windows sectors',to_regclass('public.print_sectors') is not null),
 ('Windows presence',to_regclass('public.pitacco_windows_presence') is not null),
 ('Android pilot table',to_regclass('pitacco_private.android_print_pilot') is not null),
 ('Android print enabled RPC',to_regprocedure('public.pitacco_android_print_enabled(uuid)') is not null),
 ('Android push settings',to_regclass('pitacco_private.merchant_push_settings') is not null),
 ('canonical checkout',to_regprocedure('public.pitacco_loyalty_checkout(text,uuid,text,text,text,jsonb,text,text,text,text,text,text,uuid,timestamptz,text)') is not null),
 ('Flex rate history already installed',to_regclass('pitacco_private.flex_rate_history') is not null),
 ('Flex rate resolver',to_regprocedure('pitacco_private.flex_cycle_rate(uuid,date,integer)') is not null)
) select label,case when ok then 'PRESENTE' else 'AUSENTE - REVISAR' end as status from required;
with staged(label,present) as (values
 ('staff profiles',to_regclass('pitacco_private.staff_access_proposals') is not null),
 ('staff bindings',to_regclass('pitacco_private.staff_access_bindings') is not null),
 ('local service settings',to_regclass('pitacco_private.local_service_settings') is not null),
 ('local service tabs',to_regclass('pitacco_private.local_service_tabs') is not null),
 ('cashier receipt guard',to_regclass('pitacco_private.local_service_receipt_authorizations') is not null),
 ('independent print routes',to_regclass('pitacco_private.device_print_routes') is not null)
) select label,case when present then 'JA EXISTE - REVISAR' else 'AINDA NAO INSTALADO' end as status from staged;
rollback;
