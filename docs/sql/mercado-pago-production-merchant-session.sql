-- Merchant pilot uses the normal authenticated store session.
-- Do not change Control Center, vault or provider-release MFA policies.
begin;
create or replace function public.pitacco_mp_production_oauth_authorize(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(auth.jwt()->>'aal' in ('aal1','aal2'),false) or not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object('actor',auth.uid(),'session_id',auth.jwt()->>'session_id','store_id',p_store);
end $f$;
revoke all on function public.pitacco_mp_production_oauth_authorize(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_production_oauth_authorize(uuid) to authenticated;
commit;
