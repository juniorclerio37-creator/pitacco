-- Read-only catalog checks. No customer rows, tokens, credentials or mutations.
begin read only;
select current_database() as database_name, current_setting('server_version') as postgres_version;
with checks(label,ok) as (values
 ('orders',to_regclass('public.orders') is not null),
 ('print_devices',to_regclass('public.print_devices') is not null),
 ('print_jobs',to_regclass('public.print_jobs') is not null),
 ('print_sectors',to_regclass('public.print_sectors') is not null),
 ('windows_presence',to_regclass('public.pitacco_windows_presence') is not null),
 ('private_schema',to_regnamespace('pitacco_private') is not null),
 ('ifood_contacts',to_regclass('public.pitacco_delivery_customer_contacts') is not null),
 ('auto_print_preferences',to_regclass('pitacco_private.auto_print_preferences') is not null),
 ('manager_access',to_regprocedure('public.is_store_manager(uuid)') is not null),
 ('current_print_authorization',to_regprocedure('public.pitacco_windows_print_authorized_ids(uuid,uuid)') is not null),
 ('print_claim',to_regprocedure('public.claim_print_jobs(uuid,uuid)') is not null),
 ('print_ack',to_regprocedure('public.ack_print_job(uuid,uuid,text,text)') is not null),
 ('windows_connection',to_regprocedure('public.pitacco_windows_connection(uuid)') is not null),
 ('print_unbind',to_regprocedure('public.pitacco_unbind_print_device(uuid,uuid)') is not null),
 ('print_auto_status',to_regprocedure('public.pitacco_auto_print_status(uuid)') is not null),
 ('print_auto_setting',to_regprocedure('public.pitacco_set_auto_print(uuid,boolean)') is not null),
 ('global_acceptance',to_regprocedure('public.pitacco_set_global_acceptance_mode(uuid,boolean)') is not null),
 ('auth_sessions',to_regclass('auth.sessions') is not null),
 ('android_print_pilot',to_regclass('pitacco_private.android_print_pilot') is not null),
 ('android_print_enabled_rpc',to_regprocedure('public.pitacco_android_print_enabled(uuid)') is not null),
 ('android_print_binding_rpc',to_regprocedure('public.pitacco_bind_android_print_device(uuid,uuid)') is not null),
 ('android_print_permit_rpc',to_regprocedure('public.pitacco_android_begin_print(uuid,uuid,uuid)') is not null),
 ('merchant_push_settings',to_regclass('pitacco_private.merchant_push_settings') is not null),
 ('merchant_push_registration_rpc',to_regprocedure('public.pitacco_register_merchant_push(uuid,uuid,text)') is not null),
 ('merchant_push_claim_rpc',to_regprocedure('public.pitacco_claim_merchant_push()') is not null),
 ('merchant_push_finish_rpc',to_regprocedure('public.pitacco_finish_merchant_push(uuid,text,text)') is not null)
) select label,case when ok then 'PRESENTE' else 'AUSENTE' end as status from checks;
select table_name,column_name from information_schema.columns
where table_schema='public' and ((table_name='print_devices' and column_name in ('device_id','bound_at','platform')) or (table_name='print_jobs' and column_name in ('device_id','request_id','state','created_at')) or (table_name='print_sectors' and column_name in ('width','kitchen_enabled_since')))
order by table_name,column_name;
rollback;
