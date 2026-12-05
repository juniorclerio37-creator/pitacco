-- Private checkout preparation. No merchant activation, no public RPC,
-- no external provider call. The default disabled flag must remain false
-- until an independently tested payment finalizer and refund path exist.
begin;
create table if not exists pitacco_private.mp_commercial_pix_release(
 singleton boolean primary key default true check(singleton),
 enabled boolean not null default false
);
insert into pitacco_private.mp_commercial_pix_release(singleton) values(true) on conflict do nothing;
create table if not exists pitacco_private.mp_commercial_pix_store(
 store_id uuid primary key references public.stores(id) on delete cascade,
 enabled boolean not null default false
);
alter table pitacco_private.mp_commercial_pix_release enable row level security;
alter table pitacco_private.mp_commercial_pix_store enable row level security;
revoke all on pitacco_private.mp_commercial_pix_release,pitacco_private.mp_commercial_pix_store from public,anon,authenticated,service_role;
create or replace function pitacco_private.mp_commercial_pix_ready(p_store uuid)
returns boolean language sql stable set search_path='' as $f$
 select exists(select 1 from pitacco_private.mp_commercial_pix_release where singleton and enabled)
 and exists(select 1 from pitacco_private.mp_commercial_pix_store where store_id=p_store and enabled)
 and not coalesce(pitacco_private.commercial_orders_blocked(p_store),true)
 and exists(select 1 from pitacco_private.mp_production_oauth_connection c
  join pitacco_private.integration_credential_vault v on v.store_id=c.store_id and v.provider='mercado-pago' and v.environment='production' and v.revision=c.credential_revision and v.revoked_at is null
  join pitacco_private.integration_credential_vault p on p.store_id is null and p.provider='mercado-pago' and p.environment='production' and p.revision=c.platform_revision and p.revoked_at is null
  where c.store_id=p_store and c.expires_at>now()+interval '1 hour')
$f$;
revoke all on function pitacco_private.mp_commercial_pix_ready(uuid) from public,anon,authenticated,service_role;

-- Add a separate online payment method without placing it into the normal
-- PDV/public configuration arrays or altering manual Pix. Keep existing
-- checkout behavior for every other method.
do $migration$
declare d text; anchor text:='select coalesce(p_payment=any(methods) or';
begin
 d:=pg_get_functiondef('pitacco_private.checkout_channel_payment_allowed(uuid,uuid,text,text[],text[])'::regprocedure);
 if strpos(d,anchor)=0 then raise exception 'Unexpected checkout payment validation definition';end if;
 d:=replace(d,anchor,'select case when p_payment=''pix_mercado_pago'' then pitacco_private.mp_commercial_pix_ready(p_store) and not (auth.uid() is not null and public.is_store_manager(p_store) and current_setting(''pitacco.pdv_checkout_scope'',true) is not distinct from p_store::text||'':''||p_request::text) else coalesce(p_payment=any(methods) or');
 if strpos(d,'false)')=0 then raise exception 'Unexpected checkout expression';end if;
 execute replace(d,'false)','false) end');
end $migration$;
commit;
