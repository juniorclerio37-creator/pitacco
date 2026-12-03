-- Source-agnostic arrival feed, including auto-accepted and scheduled orders.
-- Preserve old clients and the original token authorization contract.
create or replace function public.pitacco_windows_watch_poll_v2(p_token text)
returns jsonb language plpgsql stable security definer set search_path='' as $body$
declare v_store uuid;v_started timestamptz;v_result jsonb;
begin
 if p_token is null or p_token !~ '^[a-f0-9]{64}$' then
   raise exception 'Token de monitoramento inválido' using errcode='42501';
 end if;
 select w.store_id,w.created_at into v_store,v_started from pitacco_private.windows_order_watch w
 join auth.sessions se on se.id=w.session_id and se.user_id=w.user_id
 join auth.users u on u.id=w.user_id and (u.banned_until is null or u.banned_until<=now())
 where w.token_hash=extensions.digest(p_token,'sha256') and w.expires_at>now()
 and (
  exists(select 1 from public.profiles p where p.id=w.user_id and p.role='admin')
  or exists(select 1 from public.store_members m where m.store_id=w.store_id
      and m.user_id=w.user_id and m.role='gestor')
 )
 and exists(select 1 from public.stores s where s.id=w.store_id);
 if v_store is null then
  raise exception 'Monitoramento expirado ou não autorizado' using errcode='42501';
 end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',q.id,'created_at',q.created_at,'new_since_watch',q.created_at>=v_started)),'[]'::jsonb)
 into v_result
 from (
  select o.id,o.created_at from public.orders o
  where o.store_id=v_store and o.created_at>=least(v_started,now()-interval '24 hours')
  order by o.created_at asc
 ) q;
 return v_result;
end $body$;
revoke all on function public.pitacco_windows_watch_poll_v2(text) from public,anon,authenticated;
grant execute on function public.pitacco_windows_watch_poll_v2(text) to anon,authenticated;
notify pgrst,'reload schema';
