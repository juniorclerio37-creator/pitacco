-- Explicit production operation authorized by the owner; run only after verified signed release,
-- sender preflight, staging/physical tests and a fresh backup. Not a migration: test environments remain disabled.
-- Keep RLS, manager checks, unique device binding, current-order filter, send permits, and opt-in push.
\set ON_ERROR_STOP on
begin;
do $preflight$
begin
 if to_regprocedure('public.pitacco_android_print_enabled(uuid)') is null
    or to_regprocedure('public.pitacco_bind_android_print_device(uuid,uuid)') is null
    or to_regprocedure('public.pitacco_android_begin_print(uuid,uuid,uuid)') is null
    or to_regprocedure('public.pitacco_register_merchant_push(uuid,uuid,text)') is null
    or to_regprocedure('public.pitacco_claim_merchant_push()') is null
    or to_regclass('pitacco_private.merchant_push_settings') is null then
  raise exception 'Dependências de produção ausentes; operação cancelada';
 end if;
 if to_regclass('cron.job') is null then raise exception 'Cron não instalado';end if;
 if not exists(select 1 from cron.job where active and command ilike '%merchant-order-push%') then
  raise exception 'Agendador de notificações do lojista não confirmado';
 end if;
end $preflight$;
-- Remove the temporary per-store pilot allowlist, NOT membership/ownership checks.
-- New stores become eligible too; no device is automatically bound or switched.
create or replace function public.pitacco_android_print_enabled(p_store uuid)
returns boolean language plpgsql stable security definer set search_path='' as $enabled$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then
  raise exception 'Sem permissao' using errcode='42501';
 end if;
 return exists(select 1 from public.stores where id=p_store);
end $enabled$;
revoke all on function public.pitacco_android_print_enabled(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_android_print_enabled(uuid) to authenticated;
update pitacco_private.merchant_push_settings set enabled=true where singleton;
do $verify$
begin
 if not exists(select 1 from pitacco_private.merchant_push_settings where singleton and enabled) then
  raise exception 'Falha ao habilitar notificações; operação cancelada';
 end if;
 if has_function_privilege('anon','public.pitacco_android_print_enabled(uuid)','EXECUTE') then
  raise exception 'Permissão anônima inesperada';
 end if;
end $verify$;
notify pgrst,'reload schema';
commit;
select 'Android disponível para gestores; vínculo e consentimento continuam obrigatórios' as status;
select enabled as merchant_push_enabled from pitacco_private.merchant_push_settings where singleton;
