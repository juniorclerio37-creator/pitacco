-- Staged after the existing tracking migrations and the partner tracking notice.
-- Preserve the existing token contract, all store branding, checkout data and
-- ordinary tracking. Sanitize the server response, not merely the UI.
begin;
do $copy$
declare f text;head text:='FUNCTION public.pitacco_track_public_order(';
begin
 if to_regprocedure('pitacco_private.track_public_order_before_return(uuid)') is not null then
  if strpos(pg_get_functiondef('public.pitacco_track_public_order(uuid)'::regprocedure),'pitacco_private.track_public_order_before_return(')=0 then raise exception 'Unexpected tracking wrapper; review before rollout';end if;
  return;
 end if;
 select pg_get_functiondef('public.pitacco_track_public_order(uuid)'::regprocedure) into f;
 if f is null or strpos(f,head)=0 or strpos(f,'tracking_token')=0 or strpos(f,'expires_at')=0 then raise exception 'Tracking contract changed; review before rollout';end if;
 execute replace(f,head,'FUNCTION pitacco_private.track_public_order_before_return(');
end $copy$;
revoke all on function pitacco_private.track_public_order_before_return(uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_track_public_order(p_token uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare j jsonb;s uuid;o uuid;own_issue boolean;closed boolean;
begin
 -- Use the same expiring token and order/store pair before any private lookup.
 if p_token is null then return null;end if;
 select c.store_id,c.order_id into s,o from public.public_checkouts c
 where c.tracking_token=p_token and c.expires_at>now() limit 1;
 if not found then return null;end if;
 j:=pitacco_private.track_public_order_before_return(p_token);
 if j is null or j->>'order_id' is distinct from o::text then return null;end if;
 closed:=coalesce(j->>'status','') in ('cancelled','rejected');
 own_issue:=coalesce(j->>'status','')='accepted' and coalesce(j->>'fulfillment','')='delivery' and exists(
  select 1 from pitacco_private.own_delivery_returns r
  join public.deliveries d on d.id=r.delivery_id and d.store_id=r.store_id and d.order_id=r.order_id and d.courier_id=r.courier_id
  where r.store_id=s and r.order_id=o and r.state in ('requested','returning','at_store','received')
    and d.logistics_provider='loja' and d.status<>'entregue'
 ) and not exists(select 1 from public.deliveries d where d.store_id=s and d.order_id=o and d.status='entregue');
 if own_issue then j:=j||jsonb_build_object('own_delivery_notice','delivery_issue','delivery_status',null,'arrived_at',null);end if;
 if own_issue or closed or j->>'partner_delivery_notice'='delivery_issue' then
  j:=j||jsonb_build_object('delivery_code',null,'courier_position',null,'delivery_eta',null,'arrived_at',null);
 end if;
 return j;
end $f$;
-- Keep the existing public token-based endpoint, never expose the base function.
revoke all on function public.pitacco_track_public_order(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_track_public_order(uuid) to anon,authenticated,service_role;
notify pgrst,'reload schema';
commit;
