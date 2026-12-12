-- Bind the credential to a courier reservation in the same transaction.
-- A volatile PL/pgSQL query after the xact lock sees the latest committed
-- cache under READ COMMITTED, rather than the caller's earlier snapshot.
begin;
create or replace function pitacco_private.food99_reserve_delivery_code_bound(
 p_store uuid,p_order uuid,p_request uuid,p_external text,p_actor uuid,p_delivery uuid,p_expected integer,
 p_app text,p_shop text,p_app_shop text,p_revision integer,p_fingerprint text,p_expiration bigint
) returns jsonb language plpgsql volatile security invoker set search_path='' as $bound$
declare j uuid;
begin
 if current_setting('transaction_isolation') is distinct from 'read committed'
 or p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_app is distinct from '5764607563784521776' or p_shop is distinct from '5764620088700830453'
 or p_app_shop is distinct from '10001' or p_revision is distinct from 3
 or p_fingerprint is null or p_fingerprint !~ '^[a-f0-9]{32}$'
 or p_expiration is null
 then return jsonb_build_object('token_unavailable',true);end if;
 if not pg_try_advisory_xact_lock(995600,353) then return jsonb_build_object('token_unavailable',true);end if;
 if not exists(
 select 1 from pitacco_99food_sandbox.token_cache t join pitacco_99food_sandbox.account a using(store_id,revision)
 where t.store_id=p_store and a.enabled and a.app_id=p_app and a.shop_id=p_shop and a.app_shop_id=p_app_shop
 and t.revision=p_revision and md5(t.token_cipher)=p_fingerprint and t.expiration_raw=p_expiration
 and t.expiration_raw>extract(epoch from clock_timestamp())+30
 and not exists(select 1 from pitacco_99food_sandbox.token_gate g where g.app_id=p_app and g.reserved_until>clock_timestamp()
 and not coalesce(g.operation in ('get','refresh') and g.reserved_until=t.upkeep_confirmed_lease and t.upkeep_confirmed_at is not null and t.updated_at=t.upkeep_confirmed_at,false))
 ) then return jsonb_build_object('token_unavailable',true);end if;
 j:=pitacco_private.food99_reserve_delivery_code(p_store,p_order,p_request,p_external,p_actor,p_delivery,p_expected);
 return jsonb_build_object('id',j);
end $bound$;
revoke all on function pitacco_private.food99_reserve_delivery_code_bound(uuid,uuid,uuid,text,uuid,uuid,integer,text,text,text,integer,text,bigint) from public,anon,authenticated,service_role;
do $grant$
begin
 if exists(select 1 from pg_roles where rolname='pitacco_99food_courier') then
  grant execute on function pitacco_private.food99_reserve_delivery_code_bound(uuid,uuid,uuid,text,uuid,uuid,integer,text,text,text,integer,text,bigint) to pitacco_99food_courier;
 end if;
end $grant$;
commit;
