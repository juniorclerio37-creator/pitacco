-- Restrict the commercial rollout independently of the merchant switch.
-- Installation leaves every new commercial charge disabled; existing OAuth,
-- other payment methods and recovery of previously recorded payments are unchanged.
begin;
create table if not exists pitacco_private.mp_commercial_pix_rollout_scope(
 singleton boolean primary key default true check(singleton),
 allow_all_stores boolean not null default false
);
create table if not exists pitacco_private.mp_commercial_pix_rollout_store(
 store_id uuid primary key references public.stores(id) on delete cascade
);
alter table pitacco_private.mp_commercial_pix_rollout_scope enable row level security;
alter table pitacco_private.mp_commercial_pix_rollout_store enable row level security;
revoke all on pitacco_private.mp_commercial_pix_rollout_scope,pitacco_private.mp_commercial_pix_rollout_store from public,anon,authenticated,service_role;
insert into pitacco_private.mp_commercial_pix_rollout_scope(singleton) values(true) on conflict do nothing;
create or replace function pitacco_private.mp_commercial_pix_eligible(p_store uuid)
returns boolean language sql stable set search_path='' as $f$
 select exists(select 1 from pitacco_private.mp_commercial_pix_release where singleton and enabled)
 and exists(select 1 from pitacco_private.mp_commercial_pix_rollout_scope r where r.singleton and
   (r.allow_all_stores or exists(select 1 from pitacco_private.mp_commercial_pix_rollout_store a where a.store_id=p_store)))
 and not coalesce(pitacco_private.commercial_orders_blocked(p_store),true)
 and exists(select 1 from pitacco_private.mp_production_oauth_connection c
  join pitacco_private.integration_credential_vault v on v.store_id=c.store_id and v.provider='mercado-pago' and v.environment='production' and v.revision=c.credential_revision and v.revoked_at is null
  join pitacco_private.integration_credential_vault p on p.store_id is null and p.provider='mercado-pago' and p.environment='production' and p.revision=c.platform_revision and p.revoked_at is null
  where c.store_id=p_store and c.expires_at>now()+interval '1 hour'
   and not exists(select 1 from pitacco_private.mp_oauth_renewal_attempt a where a.store_id=c.store_id and a.credential_revision=c.credential_revision and a.state in ('claimed','review_required')))
$f$;
revoke all on function pitacco_private.mp_commercial_pix_eligible(uuid) from public,anon,authenticated,service_role;
commit;
