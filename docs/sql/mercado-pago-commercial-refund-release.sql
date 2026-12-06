-- Add commercial consent without reapplying the homologated refund worker.
-- Installation does not authorize money movement or enable new charges.
begin;
create table if not exists pitacco_private.mp_commercial_refund_release(
 singleton boolean primary key default true check(singleton),
 enabled boolean not null default false
);
insert into pitacco_private.mp_commercial_refund_release(singleton) values(true) on conflict do nothing;
create table if not exists pitacco_private.mp_commercial_refund_consent(
 store_id uuid primary key references public.stores(id) on delete cascade,
 merchant_user_id text not null check(merchant_user_id ~ '^[1-9][0-9]{0,29}$'),
 authorized_at timestamptz not null default now(),
 actor uuid not null
);
alter table pitacco_private.mp_commercial_refund_release enable row level security;
alter table pitacco_private.mp_commercial_refund_consent enable row level security;
revoke all on pitacco_private.mp_commercial_refund_release,pitacco_private.mp_commercial_refund_consent
 from public,anon,authenticated,service_role;

create or replace function pitacco_private.mp_commercial_refund_scope_allowed(p_intent uuid,p_store uuid,p_merchant text)
returns boolean language sql stable set search_path='' as $f$
 select exists(select 1 from pitacco_private.mp_commercial_refund_scope s
   where s.store_id=p_store and s.merchant_user_id=p_merchant and s.approved_until>now())
 or (
  exists(select 1 from pitacco_private.mp_commercial_refund_release where singleton and enabled)
  and exists(select 1 from pitacco_private.mp_commercial_refund_consent a
   join pitacco_private.mp_commercial_pix_intent i on i.store_id=a.store_id and i.merchant_user_id=a.merchant_user_id
   join pitacco_private.mp_production_oauth_connection c on c.store_id=a.store_id and c.merchant_user_id=a.merchant_user_id
   where i.id=p_intent and a.store_id=p_store and a.merchant_user_id=p_merchant
    and i.created_at>=a.authorized_at and c.expires_at>now())
 )
$f$;
revoke all on function pitacco_private.mp_commercial_refund_scope_allowed(uuid,uuid,text) from public,anon,authenticated,service_role;

create or replace function pitacco_private.mp_commercial_refund_enqueue(p_order uuid)
returns void language plpgsql set search_path='' as $f$
declare actor_id uuid:=auth.uid(); sid text:=auth.jwt()->>'session_id';
 r pitacco_private.mp_commercial_refund%rowtype;
begin
 insert into pitacco_private.mp_commercial_refund
  (intent_id,order_id,store_id,merchant_user_id,payment_id,amount_cents,actor,actor_session)
 select i.id,i.order_id,i.store_id,i.merchant_user_id,i.payment_id,i.amount_cents,actor_id,sid
 from pitacco_private.mp_commercial_cancelled_pix i
 where i.order_id=p_order and i.payment_status='approved' and pitacco_private.mp_commercial_refund_scope_allowed(i.id,i.store_id,i.merchant_user_id)
  and coalesce(pitacco_private.integration_lalamove_manager_allowed(i.store_id,actor_id,sid),false)
 on conflict do nothing returning * into r;
 if found then
  insert into public.operation_audit(store_id,order_id,actor,action,details)
  values(r.store_id,r.order_id,r.actor,'mp_pix_refund_queued',jsonb_build_object('refund_id',r.id));
 end if;
end $f$;

create or replace function pitacco_private.mp_commercial_refund_authorized(r pitacco_private.mp_commercial_refund)
returns boolean language sql stable set search_path='' as $f$
 select r.created_at>now()-interval '15 minutes'
  and coalesce(pitacco_private.integration_lalamove_manager_allowed(r.store_id,r.actor,r.actor_session),false)
  and pitacco_private.mp_commercial_refund_scope_allowed(r.intent_id,r.store_id,r.merchant_user_id)
$f$;


-- A single explicit consent from the current manager, using the existing Pix toggle.
-- Never accept a merchant id, payment id or amount from the browser.
create or replace function public.pitacco_mp_commercial_store_enable_with_refunds(p_store uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_connection%rowtype;
begin
 perform public.pitacco_mp_commercial_store_status(p_store);
 if not exists(select 1 from pitacco_private.mp_commercial_refund_release where singleton and enabled)
 or not coalesce(pitacco_private.mp_commercial_pix_eligible(p_store),false) then
  raise exception 'Pix com devolução indisponível' using errcode='42501';
 end if;
 select * into c from pitacco_private.mp_production_oauth_connection
 where store_id=p_store and expires_at>now() for update;
 if not found then raise exception 'Conta indisponível'; end if;
 insert into pitacco_private.mp_commercial_refund_consent(store_id,merchant_user_id,actor)
 values(p_store,c.merchant_user_id,auth.uid())
 on conflict(store_id) do update set merchant_user_id=excluded.merchant_user_id,
  authorized_at=excluded.authorized_at,actor=excluded.actor
 where pitacco_private.mp_commercial_refund_consent.merchant_user_id is distinct from excluded.merchant_user_id;
 return public.pitacco_mp_commercial_store_set(p_store,true);
end $f$;
revoke all on function public.pitacco_mp_commercial_store_enable_with_refunds(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_commercial_store_enable_with_refunds(uuid) to authenticated;

-- Old clients may still change the legacy charge preference, but cannot bypass
-- the consent requirement once the commercial refund gate is enabled.
create or replace function pitacco_private.mp_commercial_pix_ready(p_store uuid)
returns boolean language sql stable set search_path='' as $f$
 select pitacco_private.mp_commercial_pix_eligible(p_store)
 and exists(select 1 from pitacco_private.mp_commercial_pix_store where store_id=p_store and enabled)
 and exists(select 1 from pitacco_private.mp_commercial_refund_release where singleton and enabled)
 and exists(select 1 from pitacco_private.mp_commercial_refund_consent a
   join pitacco_private.mp_production_oauth_connection c using(store_id,merchant_user_id)
   where a.store_id=p_store and c.expires_at>now())
$f$;

create or replace function public.pitacco_mp_commercial_store_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object('available',pitacco_private.mp_commercial_pix_eligible(p_store) and exists(select 1 from pitacco_private.mp_commercial_refund_release where singleton and enabled),
 'enabled',exists(select 1 from pitacco_private.mp_commercial_pix_store where store_id=p_store and enabled),
 'active',pitacco_private.mp_commercial_pix_ready(p_store),
 'refund_consent_required',exists(select 1 from pitacco_private.mp_commercial_refund_release where singleton and enabled),
 'refund_authorized',exists(select 1 from pitacco_private.mp_commercial_refund_consent a
  join pitacco_private.mp_production_oauth_connection c using(store_id,merchant_user_id)
  where a.store_id=p_store and c.expires_at>now()));
end $f$;
create or replace function pitacco_private.mp_commercial_pix_claim(p_intent uuid)
returns boolean language plpgsql security invoker set search_path='' as $f$
begin
 update pitacco_private.mp_commercial_pix_intent a set dispatch_state='claimed'
 where a.id=p_intent and pitacco_private.mp_commercial_pix_ready(a.store_id) and a.dispatch_state='reserved' and a.abandoned_at is null and a.expires_at>now()+interval '30 minutes'
 and exists(select 1 from pitacco_private.mp_commercial_refund_consent x where x.store_id=a.store_id and x.merchant_user_id=a.merchant_user_id and a.created_at>=x.authorized_at)
 and exists(select 1 from pitacco_private.mp_production_oauth_connection c where c.store_id=a.store_id and c.merchant_user_id=a.merchant_user_id and c.platform_revision=a.platform_revision and c.credential_revision=a.credential_revision and c.expires_at>now())
 and exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id=a.store_id and v.revision=a.credential_revision and v.revoked_at is null)
 and exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id is null and v.revision=a.platform_revision and v.revoked_at is null);
 return found;
end $f$;
revoke all on function pitacco_private.mp_commercial_pix_claim(uuid) from public,anon,authenticated,service_role;

commit;
