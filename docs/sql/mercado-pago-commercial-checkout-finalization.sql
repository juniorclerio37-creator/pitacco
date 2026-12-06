-- Finalize a paid immutable checkout once. Internal-only; no provider calls.
-- If inventory, opening hours, quote, coupon, price or plan changes after
-- payment, preserve the approved payment and queue it for reconciliation.
-- No commercial release until refund/recovery and live verification exist.
begin;
alter table pitacco_private.mp_commercial_pix_intent
 add column if not exists finalized_at timestamptz,
 add column if not exists finalization_state text not null default 'waiting' check(finalization_state in ('waiting','completed','review_required')),
 add column if not exists checkout_result jsonb,
 add column if not exists review_at timestamptz;
create or replace function pitacco_private.mp_commercial_checkout_finalize(p_intent uuid)
returns jsonb language plpgsql security invoker set search_path='' as $f$
declare a pitacco_private.mp_commercial_pix_intent%rowtype; p jsonb; r jsonb; oid uuid; s uuid;
begin
 -- Same lock order as preparation; the immutable intent row serializes retries.
 select store_id,checkout_id into s,oid from pitacco_private.mp_commercial_pix_intent where id=p_intent;
 if not found then raise exception 'Pagamento indisponível' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-pix:'||s::text||':'||oid::text,0));
 select * into a from pitacco_private.mp_commercial_pix_intent where id=p_intent for update;
 if a.finalization_state='completed' and a.order_id is not null and a.checkout_result is not null then
  return jsonb_build_object('state','completed','order',a.checkout_result,'payment_status',a.payment_status);
 end if;
 if a.dispatch_state<>'recorded' or a.payment_status is distinct from 'approved' or a.approved_at is null or a.payment_id is null then
  return jsonb_build_object('state','waiting','payment_status',a.payment_status);
 end if;
 if a.finalization_state='review_required' then return jsonb_build_object('state','review_required','payment_status',a.payment_status);end if;
 p:=a.checkout_payload;
 begin
  if p is null or a.order_id is not null or (p->>'request')::uuid is distinct from a.checkout_id or (p->>'expected_cents')::integer is distinct from a.amount_cents then raise exception 'Snapshot inválido';end if;
  if not exists(select 1 from public.public_menu_settings where store_id=a.store_id and slug=p->>'slug') then raise exception 'Cardápio alterado';end if;
  if p->>'price_revision' is not null then
   r:=public.pitacco_confirm_priced_public_checkout(p->>'slug',a.checkout_id,p->>'customer',p->>'phone',p->>'address',p->'items',p->>'fulfillment','pix_mercado_pago',p->>'notes',a.amount_cents::bigint,(p->>'price_revision')::bigint,p->>'key',p->>'coupon',p->>'reward',(p->>'quote')::uuid,(p->>'scheduled_for')::timestamptz,(p->>'use_loyalty')::boolean);
  elsif (p->>'use_loyalty')::boolean then
   r:=public.pitacco_loyalty_checkout(p->>'slug',a.checkout_id,p->>'customer',p->>'phone',p->>'address',p->'items',p->>'fulfillment','pix_mercado_pago',p->>'notes',coalesce(p->>'key',''),coalesce(p->>'coupon',''),coalesce(p->>'reward',''),(p->>'quote')::uuid,(p->>'scheduled_for')::timestamptz,null);
  elsif p->>'fulfillment'='delivery' then
   r:=public.pitacco_checkout_quoted_delivery(p->>'slug',a.checkout_id,p->>'customer',p->>'phone',p->>'address',p->'items',p->>'fulfillment','pix_mercado_pago',p->>'notes',(p->>'quote')::uuid,(p->>'scheduled_for')::timestamptz);
  elsif p->>'scheduled_for' is not null then
   r:=public.pitacco_checkout_scheduled_order(p->>'slug',a.checkout_id,p->>'customer',p->>'phone',p->>'address',p->'items',p->>'fulfillment','pix_mercado_pago',p->>'notes',(p->>'scheduled_for')::timestamptz);
  else
   r:=public.checkout_public_order(p->>'slug',a.checkout_id,p->>'customer',p->>'phone',p->>'address',p->'items',p->>'fulfillment','pix_mercado_pago',p->>'notes');
  end if;
  oid:=(r->>'order_id')::uuid;
  if oid is null or not exists(select 1 from pitacco_private.mp_commercial_pix_intent i join public.orders o on o.id=i.order_id join public.public_checkouts pc on pc.order_id=o.id and pc.store_id=o.store_id and pc.request_id=o.request_id where i.id=a.id and i.order_id=oid and o.store_id=a.store_id and o.request_id=a.checkout_id and round(o.gross*100)::integer=a.amount_cents and o.receipt->>'mp_payment_id'=a.payment_id and o.receipt->>'payment_status'='paid') then raise exception 'Pedido pago não confirmado';end if;
  r:=r||jsonb_build_object('payment_status','paid','amount_to_collect',0);
  update pitacco_private.mp_commercial_pix_intent set finalized_at=now(),finalization_state='completed',checkout_result=r where id=a.id;
  return jsonb_build_object('state','completed','order',r,'payment_status','approved');
 exception when others then
  -- The subtransaction rolls back every partial order effect. Do not leak
  -- raw exception text or create a second charge. Preserve paid intent.
  update pitacco_private.mp_commercial_pix_intent set finalization_state='review_required',review_at=now() where id=a.id;
  return jsonb_build_object('state','review_required','payment_status','approved');
 end;
end $f$;
revoke all on function pitacco_private.mp_commercial_checkout_finalize(uuid) from public,anon,authenticated,service_role;

-- Resolve checkout ownership without returning the digest or customer details.
-- Pending transactions can be recovered even when new sales are disabled.
create or replace function public.pitacco_mp_commercial_client_status(p_slug text,p_request uuid,p_capability text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a pitacco_private.mp_commercial_pix_intent%rowtype;
begin
 if p_capability is null or p_capability !~ '^[0-9a-f]{64}$' or p_request is null then raise exception 'Checkout indisponível' using errcode='42501';end if;
 select i.* into a from pitacco_private.mp_commercial_pix_intent i
 join public.public_menu_settings m on m.store_id=i.store_id and m.slug=p_slug
 where i.checkout_id=p_request and i.client_capability_hash=encode(sha256(convert_to(p_capability,'UTF8')),'hex');
 if not found then raise exception 'Checkout indisponível' using errcode='42501';end if;
 return jsonb_build_object('intent_id',a.id,'checkout_id',a.checkout_id,'store_id',a.store_id,'amount_cents',a.amount_cents,'expires_at',a.expires_at,'dispatch_state',a.dispatch_state,'payment_status',a.payment_status,'finalization_state',a.finalization_state,'restart_allowed',((a.dispatch_state='recorded' and a.payment_status in ('cancelled','rejected') and a.approved_at is null and a.order_id is null and a.finalization_state='waiting') or (a.dispatch_state='reserved' and a.abandoned_at is not null and a.payment_id is null and a.payment_status is null and a.order_id is null)),'order',case when a.finalization_state='completed' and a.order_id is not null then a.checkout_result else null end);
end $f$;
revoke all on function public.pitacco_mp_commercial_client_status(text,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_commercial_client_status(text,uuid,text) to service_role;


-- Read-only merchant review queue. No payment or order mutation.
create or replace function public.pitacco_mp_commercial_review_list(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(to_jsonb(q) order by q.review_at desc) from (
  select id as intent_id,checkout_id,payment_id,amount_cents,payment_status,finalization_state,review_at
  from pitacco_private.mp_commercial_pix_intent
  where store_id=p_store and finalization_state='review_required' and payment_status='approved' and order_id is null
  order by review_at desc limit 100
 ) q),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_mp_commercial_review_list(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_commercial_review_list(uuid) to authenticated;


-- No provider request can start after this transaction permanently fences a
-- reservation. An already claimed or recorded attempt can never be abandoned.
create or replace function public.pitacco_mp_commercial_close_expired_reservation(p_slug text,p_request uuid,p_capability text)
returns boolean language plpgsql security definer set search_path='' as $f$
declare s uuid; a pitacco_private.mp_commercial_pix_intent%rowtype;
begin
 if p_capability is null or p_capability !~ '^[0-9a-f]{64}$' or p_request is null then raise exception 'Checkout indisponível' using errcode='42501';end if;
 select store_id into s from public.public_menu_settings where slug=p_slug;
 if s is null then return false;end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-renewal:'||s::text,0));
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-pix:'||s::text||':'||p_request::text,0));
 select * into a from pitacco_private.mp_commercial_pix_intent where store_id=s and checkout_id=p_request and client_capability_hash=encode(sha256(convert_to(p_capability,'UTF8')),'hex') for update;
 if not found or a.dispatch_state<>'reserved' or a.payment_id is not null or a.payment_status is not null or a.approved_at is not null or a.order_id is not null then return false;end if;
 if a.abandoned_at is not null then return true;end if;
 if a.expires_at>now()+interval '30 minutes' then return false;end if;
 update pitacco_private.mp_commercial_pix_intent set abandoned_at=now() where id=a.id;
 return true;
end $f$;
revoke all on function public.pitacco_mp_commercial_close_expired_reservation(text,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_commercial_close_expired_reservation(text,uuid,text) to service_role;

commit;
