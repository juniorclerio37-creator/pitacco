-- Private, sandbox-only renewal lease. Reuses the existing token_gate and
-- cache; never releases an active legacy reservation or changes the receiver.
begin;
-- Positive evidence only: a committed, exact renewal lease is no longer an
-- in-flight token operation. Keep its original deadline for auth rate limits.
alter table pitacco_99food_sandbox.token_cache
 add column if not exists upkeep_confirmed_lease timestamptz,
 add column if not exists upkeep_confirmed_at timestamptz,
 add column if not exists upkeep_expiration_advanced_at timestamptz;
create or replace function pitacco_private.food99_reserve_token_upkeep(
 p_store uuid,p_app text,p_shop text,p_app_shop text,p_revision integer
) returns jsonb language plpgsql security invoker set search_path='' as $lease$
declare a pitacco_99food_sandbox.account%rowtype; deadline timestamptz; n integer;
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_app is distinct from '5764607563784521776' or p_shop is distinct from '5764620088700830453'
 or p_app_shop is distinct from '10001' or p_revision is distinct from 3 then return null;end if;
 -- Shared transaction lock with journal insertion. Host flock alone cannot
 -- serialize the separate courier Edge Runtime.
 if not pg_try_advisory_xact_lock(995600,353) then return null;end if;
 select * into a from pitacco_99food_sandbox.account where store_id=p_store and app_id=p_app and shop_id=p_shop
 and app_shop_id=p_app_shop and revision=p_revision and enabled for update;
 if not found or not exists(select 1 from pitacco_99food_sandbox.enrollment where store_id=p_store)
 or not exists(select 1 from pitacco_private.food99_intake_pilots where store_id=p_store and enabled)
 then return null;end if;
 if exists(select 1 from pitacco_private.food99_action_journal where store_id=p_store and (state='reserved' or (state='api_acknowledged' and action is distinct from 'verify_code')))
 or exists(select 1 from pitacco_99food_sandbox.token_gate where app_id=p_app and reserved_until>clock_timestamp())
 then return null;end if;
 -- Bounded 125s propagation + one 31s read retry and transport/DB overhead.
 deadline:=clock_timestamp()+interval '240 seconds';
 begin
  insert into pitacco_99food_sandbox.token_gate as g(app_id,operation,reserved_until)
  values(p_app,'get',deadline),(p_app,'refresh',deadline)
  on conflict(app_id,operation) do update set reserved_until=excluded.reserved_until
   where g.reserved_until<=clock_timestamp();
  get diagnostics n=row_count;
  if n<>2 then raise exception '99FOOD_TOKEN_LEASE_CONFLICT' using errcode='55000';end if;
 exception when object_not_in_prerequisite_state then return null;end;
 return jsonb_build_object('acquired',true,'id',deadline,'secretCipher',a.secret_cipher);
end $lease$;
create or replace function pitacco_private.food99_commit_token_upkeep(
 p_store uuid,p_app text,p_shop text,p_app_shop text,p_revision integer,
 p_lease timestamptz,p_cipher text,p_expiration bigint
) returns boolean language plpgsql security invoker set search_path='' as $save$
declare stamp timestamptz;
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_app is distinct from '5764607563784521776' or p_shop is distinct from '5764620088700830453'
 or p_app_shop is distinct from '10001' or p_revision is distinct from 3
 or p_lease is null or p_lease<=clock_timestamp()
 or p_cipher is null or length(p_cipher) not between 39 and 5600 or p_cipher !~ '^[A-Za-z0-9_-]+$'
 or p_expiration is null or p_expiration<=extract(epoch from clock_timestamp()) or p_expiration>253402300799
 then return false;end if;
 perform 1 from pitacco_99food_sandbox.account where store_id=p_store and app_id=p_app and shop_id=p_shop
 and app_shop_id=p_app_shop and revision=p_revision and enabled for update;
 if not found or not exists(select 1 from pitacco_99food_sandbox.enrollment where store_id=p_store)
 or not exists(select 1 from pitacco_private.food99_intake_pilots where store_id=p_store and enabled)
 then return false;end if;
 perform 1 from pitacco_99food_sandbox.token_gate where app_id=p_app and operation in ('get','refresh') order by operation for update;
 if (select count(*) from pitacco_99food_sandbox.token_gate where app_id=p_app and operation in ('get','refresh')
 and reserved_until=p_lease and reserved_until>clock_timestamp())<>2 then return false;end if;
 if exists(select 1 from pitacco_99food_sandbox.token_cache where store_id=p_store and revision=p_revision and expiration_raw>p_expiration) then return false;end if;
 stamp:=clock_timestamp();
 insert into pitacco_99food_sandbox.token_cache(store_id,revision,token_cipher,expiration_raw,updated_at,upkeep_confirmed_lease,upkeep_confirmed_at)
 values(p_store,p_revision,p_cipher,p_expiration,stamp,p_lease,stamp)
 on conflict(store_id) do update set revision=excluded.revision,token_cipher=excluded.token_cipher,
 expiration_raw=excluded.expiration_raw,updated_at=excluded.updated_at,
 upkeep_confirmed_lease=excluded.upkeep_confirmed_lease,upkeep_confirmed_at=excluded.upkeep_confirmed_at,
 upkeep_expiration_advanced_at=case when excluded.expiration_raw>token_cache.expiration_raw
 then excluded.updated_at else token_cache.upkeep_expiration_advanced_at end;
 -- Keep both auth cooldown deadlines. Only a matching committed cache
 -- version may permit order traffic before the cooldown expires.
 return true;
end $save$;
-- Only a durable reservation can precede a provider POST. Reject insertion
-- during a new/in-flight renewal, using the same transaction lock.
-- Positive PIN acknowledgements may recover with a fresh token; no re-POST.
create or replace function pitacco_private.food99_guard_token_action()
returns trigger language plpgsql security invoker set search_path='' as $guard$
begin
 if new.store_id is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid or new.state is distinct from 'reserved' then return new;end if;
 if not pg_try_advisory_xact_lock(995600,353) then
  raise exception '99FOOD_TOKEN_UNAVAILABLE' using errcode='55000';
 end if;
 if not exists(
  select 1 from pitacco_99food_sandbox.account a
  join pitacco_99food_sandbox.token_cache t using(store_id,revision)
  where a.store_id=new.store_id and a.app_id='5764607563784521776'
  and a.shop_id='5764620088700830453' and a.app_shop_id='10001' and a.revision=3 and a.enabled
  and t.expiration_raw>extract(epoch from clock_timestamp())+30
  and not exists(select 1 from pitacco_99food_sandbox.token_gate g
   where g.app_id=a.app_id and g.reserved_until>clock_timestamp()
   and not coalesce(g.operation in ('get','refresh') and g.reserved_until=t.upkeep_confirmed_lease
    and t.upkeep_confirmed_at is not null and t.updated_at=t.upkeep_confirmed_at,false))
 ) then raise exception '99FOOD_TOKEN_UNAVAILABLE' using errcode='55000';end if;
 return new;
end $guard$;
revoke all on function pitacco_private.food99_guard_token_action() from public,anon,authenticated,service_role;
drop trigger if exists food99_guard_token_action on pitacco_private.food99_action_journal;
create trigger food99_guard_token_action before insert on pitacco_private.food99_action_journal
 for each row execute function pitacco_private.food99_guard_token_action();
revoke all on function pitacco_private.food99_reserve_token_upkeep(uuid,text,text,text,integer),
 pitacco_private.food99_commit_token_upkeep(uuid,text,text,text,integer,timestamptz,text,bigint)
 from public,anon,authenticated,service_role;
commit;
