-- Apply after commercial checkout finalization, webhook and cancelled payment review.
begin;

-- Empty by default. Only an authorized database operator provisions a time-bounded
-- homologation scope for a specific store and receiving account.
create table if not exists pitacco_private.mp_commercial_refund_scope (
 store_id uuid primary key references public.stores(id) on delete cascade,
 merchant_user_id text not null check (merchant_user_id ~ '^[1-9][0-9]{0,29}$'),
 approved_until timestamptz not null check (isfinite(approved_until))
);
create table if not exists pitacco_private.mp_commercial_refund (
 id uuid primary key default gen_random_uuid(),
 intent_id uuid not null unique references pitacco_private.mp_commercial_pix_intent(id),
 order_id uuid not null unique,
 store_id uuid not null references public.stores(id),
 merchant_user_id text not null,
 payment_id text not null unique,
 amount_cents integer not null check (amount_cents > 0),
 actor uuid not null,
 actor_session text not null,
 created_at timestamptz not null default now(),
 state text not null default 'queued' check (state in ('queued','processing','refunded','review_required')),
 reason text,
 next_check_at timestamptz not null default now(),
 dispatch_at timestamptz,
 lease uuid
);
alter table pitacco_private.mp_commercial_refund_scope enable row level security;
alter table pitacco_private.mp_commercial_refund enable row level security;
revoke all on pitacco_private.mp_commercial_refund_scope,pitacco_private.mp_commercial_refund
 from public,anon,authenticated,service_role;
create index if not exists mp_commercial_refund_runnable
 on pitacco_private.mp_commercial_refund(next_check_at,id) where state in ('queued','processing');

-- Deduce the payment solely from the completed checkout and its persisted order.
create or replace view pitacco_private.mp_commercial_cancelled_pix as
 select i.*
 from pitacco_private.mp_commercial_pix_intent i
 join public.orders o on o.id=i.order_id and o.store_id=i.store_id and o.request_id=i.checkout_id
 join public.public_checkouts c on c.request_id=i.checkout_id and c.order_id=o.id and c.store_id=o.store_id
 where o.source='proprio' and o.status='cancelled'
   and i.finalization_state='completed' and i.dispatch_state='recorded'
   and i.approved_at is not null and round(o.gross*100)=i.amount_cents
   and o.receipt->>'payment_status'='paid' and i.payment_id=o.receipt->>'mp_payment_id';
revoke all on pitacco_private.mp_commercial_cancelled_pix from public,anon,authenticated,service_role;

create or replace function pitacco_private.mp_commercial_refund_enqueue(p_order uuid)
returns void language plpgsql set search_path='' as $f$
declare actor_id uuid:=auth.uid(); sid text:=auth.jwt()->>'session_id';
 r pitacco_private.mp_commercial_refund%rowtype;
begin
 insert into pitacco_private.mp_commercial_refund
  (intent_id,order_id,store_id,merchant_user_id,payment_id,amount_cents,actor,actor_session)
 select i.id,i.order_id,i.store_id,i.merchant_user_id,i.payment_id,i.amount_cents,actor_id,sid
 from pitacco_private.mp_commercial_cancelled_pix i
 join pitacco_private.mp_commercial_refund_scope s using (store_id,merchant_user_id)
 where i.order_id=p_order and i.payment_status='approved' and s.approved_until>now()
  and pitacco_private.integration_lalamove_manager_allowed(i.store_id,actor_id,sid)
 on conflict do nothing returning * into r;
 if found then
  insert into public.operation_audit(store_id,order_id,actor,action,details)
  values(r.store_id,r.order_id,r.actor,'mp_pix_refund_queued',jsonb_build_object('refund_id',r.id));
 end if;
end $f$;

create or replace function pitacco_private.mp_commercial_refund_authorized(r pitacco_private.mp_commercial_refund)
returns boolean language sql stable set search_path='' as $f$
 select r.created_at>now()-interval '15 minutes'
  and pitacco_private.integration_lalamove_manager_allowed(r.store_id,r.actor,r.actor_session)
  and exists(select 1 from pitacco_private.mp_commercial_refund_scope s
   where s.store_id=r.store_id and s.merchant_user_id=r.merchant_user_id and s.approved_until>now())
$f$;

create or replace function public.pitacco_mp_commercial_refund_claim()
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.mp_commercial_refund%rowtype;
 a pitacco_private.mp_commercial_pix_intent%rowtype;
 c pitacco_private.mp_production_oauth_connection%rowtype;
 v pitacco_private.integration_credential_vault%rowtype;
 issue text;
begin
 select * into r from pitacco_private.mp_commercial_refund
 where state in ('queued','processing') and next_check_at<=now()
 order by next_check_at,id limit 1 for update skip locked;
 if not found then return null; end if;
 update pitacco_private.mp_commercial_refund set lease=gen_random_uuid(),next_check_at=now()+interval '2 minutes'
 where id=r.id returning * into r;

 select * into a from pitacco_private.mp_commercial_cancelled_pix
 where id=r.intent_id and order_id=r.order_id and store_id=r.store_id
  and merchant_user_id=r.merchant_user_id and payment_id=r.payment_id and amount_cents=r.amount_cents;
 if not found then issue:='payment_mismatch';
 elsif r.state='queued' and a.payment_status='approved' and not pitacco_private.mp_commercial_refund_authorized(r) then
  issue:='authorization_expired';
 end if;

 if issue is null then
  select * into c from pitacco_private.mp_production_oauth_connection
   where store_id=r.store_id and merchant_user_id=r.merchant_user_id and expires_at>now();
  select * into v from pitacco_private.integration_credential_vault
   where provider='mercado-pago' and environment='production' and store_id=r.store_id
    and revision=c.credential_revision and revoked_at is null;
  if not found or not exists(select 1 from pitacco_private.integration_credential_vault
    where provider='mercado-pago' and environment='production' and store_id is null
     and revision=c.platform_revision and revoked_at is null) then
   issue:='credential_unavailable';
  end if;
 end if;
 return jsonb_build_object('id',r.id,'lease',r.lease,'state',r.state,'issue',issue,
  'may_submit',r.state='queued' and a.payment_status='approved',
  'attempt',jsonb_build_object('id',a.id,'checkout_id',a.checkout_id,'store_id',r.store_id,
   'merchant_user_id',r.merchant_user_id,'payment_id',r.payment_id,'amount_cents',r.amount_cents,
   'currency','BRL','authorized',true),
  'expires_at',c.expires_at,'credential',case when issue is null then
   jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext) end);
end $f$;

-- Burn the one-time dispatch permit before contacting Mercado Pago. A crash
-- after this commit leaves processing for read-only reconciliation.
create or replace function public.pitacco_mp_commercial_refund_begin(p_id uuid,p_lease uuid,p_revision bigint)
returns boolean language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.mp_commercial_refund%rowtype;
begin
 select * into r from pitacco_private.mp_commercial_refund
 where id=p_id and lease=p_lease and state='queued' and dispatch_at is null and next_check_at>now()
  and reason is distinct from 'provider_processing'
 for update;
 if not found or not pitacco_private.mp_commercial_refund_authorized(r) then return false; end if;
 if not exists(select 1 from pitacco_private.mp_commercial_cancelled_pix a
  join pitacco_private.mp_production_oauth_connection c using (store_id,merchant_user_id)
  join pitacco_private.integration_credential_vault v on v.store_id=c.store_id and v.revision=c.credential_revision
   and v.provider='mercado-pago' and v.environment='production' and v.revoked_at is null
  where a.id=r.intent_id and a.store_id=r.store_id and a.order_id=r.order_id
   and a.merchant_user_id=r.merchant_user_id and a.payment_id=r.payment_id and a.amount_cents=r.amount_cents
   and a.payment_status='approved' and c.credential_revision=p_revision and c.expires_at>now()
   and exists(select 1 from pitacco_private.integration_credential_vault p where p.store_id is null
    and p.provider='mercado-pago' and p.environment='production' and p.revision=c.platform_revision
    and p.revoked_at is null)) then return false; end if;
 update pitacco_private.mp_commercial_refund set state='processing', dispatch_at=now() where id=r.id;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(r.store_id,r.order_id,r.actor,'mp_pix_refund_processing',jsonb_build_object('refund_id',r.id));
 return true;
end $f$;

create or replace function public.pitacco_mp_commercial_refund_finish(
 p_id uuid,p_lease uuid,p_state text,p_reason text,p_provider_updated_at timestamptz
)
returns boolean language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.mp_commercial_refund%rowtype; saved text;
begin
 select * into r from pitacco_private.mp_commercial_refund
 where id=p_id and lease=p_lease and state in ('queued','processing') for update;
 if not found then return false; end if;
 if p_state is null or p_state not in ('queued','processing','refunded','review_required')
  or (p_state in ('queued','processing') and p_state<>r.state)
  or p_reason is null or p_reason not in ('confirmed','payment_mismatch','authorization_expired','credential_unavailable',
   'prior_partial_refund','payment_not_refundable','insufficient_balance','provider_rejected','outcome_unknown','provider_processing') then
  raise exception 'Resultado inválido';
 end if;
 if p_state='refunded' then
  if p_reason<>'confirmed' or p_provider_updated_at is null then raise exception 'Confirmação indisponível'; end if;
  saved:=pitacco_private.mp_commercial_pix_record(r.intent_id,r.store_id,r.merchant_user_id,r.amount_cents,
   r.payment_id,'refunded',p_provider_updated_at);
  if saved is distinct from 'refunded' then
   p_state:='review_required';
   p_reason:='payment_mismatch';
  end if;
 end if;
 -- A delayed network result remains unknown. After one day surface it for
 -- manual review. The signed webhook can still recognize a later refund.
 if (p_state='processing' and r.dispatch_at<now()-interval '1 day')
  or (p_state='queued' and not pitacco_private.mp_commercial_refund_authorized(r)) then
  p_state:='review_required';
 end if;
 update pitacco_private.mp_commercial_refund
 set state=p_state,reason=p_reason,lease=null,next_check_at=now()+interval '1 minute'
 where id=r.id;
 if p_state<>r.state or p_reason is distinct from r.reason then
  insert into public.operation_audit(store_id,order_id,actor,action,details)
  values(r.store_id,r.order_id,r.actor,'mp_pix_refund_'||p_state,
   jsonb_build_object('refund_id',r.id,'reason',p_reason));
 end if;
 return true;
end $f$;

revoke all on function pitacco_private.mp_commercial_refund_enqueue(uuid),
 pitacco_private.mp_commercial_refund_authorized(pitacco_private.mp_commercial_refund)
 from public,anon,authenticated,service_role;
revoke all on function public.pitacco_mp_commercial_refund_claim(),
 public.pitacco_mp_commercial_refund_begin(uuid,uuid,bigint),
 public.pitacco_mp_commercial_refund_finish(uuid,uuid,text,text,timestamptz)
 from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_commercial_refund_claim(),
 public.pitacco_mp_commercial_refund_begin(uuid,uuid,bigint),
 public.pitacco_mp_commercial_refund_finish(uuid,uuid,text,text,timestamptz) to service_role;

-- Manager-initiated cancellation of an active own order, never a courier action.
create or replace function public.pitacco_cancel_active_order(p_order uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare o public.orders%rowtype;
 reason text:=public.dg_clean_text(btrim(coalesce(p_reason,'')));
begin
 if auth.uid() is null or char_length(reason) not between 3 and 240 then
  raise exception 'Informe o motivo do cancelamento';
 end if;
 select * into o from public.orders where id=p_order and public.is_store_manager(store_id)
 and not exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='entregador') for update;
 if not found then raise exception 'Sem autorização para cancelar este pedido' using errcode='42501';end if;
 if o.source<>'proprio' then raise exception 'Use o cancelamento oficial da plataforma';end if;
 if o.status='cancelled' then return;end if;
 perform 1 from public.deliveries where order_id=o.id and store_id=o.store_id for update;
 if o.status not in ('pending','accepted') or o.preparation_status='completed' or
 exists(select 1 from public.deliveries where order_id=o.id and store_id=o.store_id and status='entregue')
 then raise exception 'Pedido já finalizado ou fora de andamento';end if;
 if exists(select 1 from public.deliveries where order_id=o.id and store_id=o.store_id and logistics_provider='marketplace' and status<>'cancelada')
 then raise exception 'Confirme o cancelamento da entrega parceira antes de cancelar o pedido';end if;
 -- Existing triggers cancel the own delivery, release unpaid Fiado and reverse loyalty.
 -- The financial queue is separate from cancellation and scoped to homologation.
 update public.orders set status='cancelled' where id=o.id;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(o.store_id,o.id,auth.uid(),'order_cancelled',jsonb_build_object('reason',reason,'previous_status',o.status,'previous_preparation',o.preparation_status,'refund_review_required',true));
 perform pitacco_private.mp_commercial_refund_enqueue(o.id);
end $$;
revoke all on function public.pitacco_cancel_active_order(uuid,text) from public,anon,authenticated;
grant execute on function public.pitacco_cancel_active_order(uuid,text) to authenticated;


create or replace function public.pitacco_mp_cancelled_payment_review(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then
  raise exception 'Sem permissão' using errcode='42501';
 end if;
 return coalesce((select jsonb_agg(to_jsonb(q) order by q.priority,q.provider_updated_at desc,q.intent_id) from (
  select i.id as intent_id, o.id as order_id, i.payment_id,i.amount_cents,i.payment_status,i.provider_updated_at,
   case when i.payment_status='refunded' then 'refunded'
    when i.payment_status='charged_back' then 'review_required'
    else coalesce(r.state,'review_required') end as refund_state,
   case when i.payment_status='approved' and r.state='review_required' then r.reason end as refund_reason,
   case when i.payment_status='approved' then 0 else 1 end as priority
  from pitacco_private.mp_commercial_pix_intent i
  join public.orders o on o.id=i.order_id and o.store_id=i.store_id and o.request_id=i.checkout_id
  left join pitacco_private.mp_commercial_refund r on r.intent_id=i.id
  where i.store_id=p_store and o.source='proprio' and o.status='cancelled'
    and i.finalization_state='completed' and i.dispatch_state='recorded'
    and i.payment_status in ('approved','refunded','charged_back')
    and i.approved_at is not null and i.payment_id is not null
    and o.receipt->>'mp_payment_id'=i.payment_id
  order by priority,i.provider_updated_at desc,i.id limit 100
 ) q),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_mp_cancelled_payment_review(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_cancelled_payment_review(uuid) to authenticated;
-- Public tracking discloses only a coarse state for the same unexpired token.
create or replace function public.pitacco_track_cancelled_pix(p_token uuid)
returns text language sql stable security definer set search_path='' as $f$
 select case
  when i.payment_status='refunded' then 'refunded'
  when i.payment_status='approved' and r.state in ('queued','processing') then 'processing'
  else 'review_required' end
 from public.public_checkouts c
 join public.orders o on o.id=c.order_id and o.store_id=c.store_id
 join pitacco_private.mp_commercial_pix_intent i on i.order_id=o.id and i.store_id=o.store_id and i.checkout_id=o.request_id
 left join pitacco_private.mp_commercial_refund r on r.intent_id=i.id
 where c.tracking_token=p_token and c.expires_at>now()
 and o.source='proprio' and o.status='cancelled'
 and i.finalization_state='completed' and i.dispatch_state='recorded'
 and i.approved_at is not null and i.payment_id is not null
 and i.payment_status in ('approved','refunded','charged_back')
 and o.receipt->>'mp_payment_id'=i.payment_id
 limit 1
$f$;
revoke all on function public.pitacco_track_cancelled_pix(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_track_cancelled_pix(uuid) to anon,authenticated;
notify pgrst,'reload schema';
commit;
