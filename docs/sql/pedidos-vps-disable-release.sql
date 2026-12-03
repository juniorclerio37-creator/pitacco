-- Emergency rollback: restores per-store authorization and disables new push dispatch.
-- Does not delete devices, jobs, registrations, or change Windows/courier settings.
\set ON_ERROR_STOP on
begin;
create or replace function public.pitacco_android_print_enabled(p_store uuid)
returns boolean language plpgsql stable security definer set search_path='' as $enabled$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissao' using errcode='42501';end if;
 return exists(select 1 from pitacco_private.android_print_pilot where store_id=p_store and enabled);
end $enabled$;
revoke all on function public.pitacco_android_print_enabled(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_android_print_enabled(uuid) to authenticated;
update pitacco_private.merchant_push_settings set enabled=false where singleton;
notify pgrst,'reload schema';
commit;
