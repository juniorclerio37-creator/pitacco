-- Customer-facing cancellation takes priority over an internal return.
-- No order, payment, return or balance record is changed by this migration.
begin;
do $guard$ begin
 if to_regprocedure('pitacco_private.track_public_order_before_return(uuid)') is null
 or strpos(pg_get_functiondef('public.pitacco_track_public_order(uuid)'::regprocedure),'pitacco_private.track_public_order_before_return(')=0 then
  raise exception 'Expected installed own-return tracking wrapper; review deployment';
 end if;
end $guard$;
create or replace function public.pitacco_track_public_order(p_token uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare j jsonb;s uuid;o uuid;sale_status text;own_issue boolean;closed boolean;return_cancelled boolean;
begin
 -- Use the same expiring token and order/store pair before any private lookup.
 if p_token is null then return null;end if;
 select c.store_id,c.order_id into s,o from public.public_checkouts c
 where c.tracking_token=p_token and c.expires_at>now() limit 1;
 if not found then return null;end if;
 j:=pitacco_private.track_public_order_before_return(p_token);
 if j is null or j->>'order_id' is distinct from o::text then return null;end if;
 -- Read the canonical sale state instead of allowing a stale tracking projection
 -- or occurrence to hide a confirmed cancellation.
 select status::text into sale_status from public.orders where id=o and store_id=s;
 if not found then return null;end if;
 if sale_status in ('cancelled','rejected') then j:=j||jsonb_build_object('status',sale_status);end if;
 closed:=coalesce(j->>'status','') in ('cancelled','rejected');
 -- A completed own return closes the cancelled delivery attempt. Show a
 -- terminal customer-facing delivery notice only when there is no replacement
 -- active delivery or completed delivery. This does NOT cancel the sale/refund.
 return_cancelled:=not closed and sale_status='accepted' and coalesce(j->>'fulfillment','')='delivery' and exists(
  select 1 from pitacco_private.own_delivery_returns r
  join public.deliveries d on d.id=r.delivery_id and d.store_id=r.store_id and d.order_id=r.order_id and d.courier_id=r.courier_id
  where r.store_id=s and r.order_id=o and r.state='received' and d.logistics_provider='loja' and d.status='cancelada'
 ) and not exists(select 1 from public.deliveries d where d.store_id=s and d.order_id=o and d.status<>'cancelada');
 own_issue:=not closed and not return_cancelled and coalesce(j->>'status','')='accepted' and coalesce(j->>'fulfillment','')='delivery' and exists(
  select 1 from pitacco_private.own_delivery_returns r
  join public.deliveries d on d.id=r.delivery_id and d.store_id=r.store_id and d.order_id=r.order_id and d.courier_id=r.courier_id
  where r.store_id=s and r.order_id=o and r.state in ('requested','returning','at_store','received')
    and d.logistics_provider='loja' and d.status<>'entregue'
 ) and not exists(select 1 from public.deliveries d where d.store_id=s and d.order_id=o and d.status='entregue');
 if closed or return_cancelled then
  j:=j||jsonb_build_object('own_delivery_notice',case when return_cancelled then 'delivery_cancelled' else null end,'partner_delivery_notice',null,'delivery_status',case when return_cancelled or sale_status='cancelled' then 'cancelada' else null end,'scheduled_for',null);
 elsif own_issue then
  j:=j||jsonb_build_object('own_delivery_notice','delivery_issue','delivery_status',null,'arrived_at',null);
 end if;
 if own_issue or closed or return_cancelled or j->>'partner_delivery_notice'='delivery_issue' then
  j:=j||jsonb_build_object('delivery_code',null,'courier_position',null,'delivery_eta',null,'arrived_at',null);
 end if;
 return j;
end $f$;
-- Keep the existing public token-based endpoint, never expose the base function.
revoke all on function public.pitacco_track_public_order(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_track_public_order(uuid) to anon,authenticated,service_role;
notify pgrst,'reload schema';
commit;
