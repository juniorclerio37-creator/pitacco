-- In-flight rotation: revoke only the usable OLD cache proof for the
-- exact lease. Never delete an auth gate or overwrite the new credential.
begin;
create or replace function pitacco_private.food99_close_old_overlap(
 p_store uuid,p_revision integer,p_lease timestamptz,p_expiration bigint
) returns boolean language plpgsql volatile security invoker set search_path='' as $close$
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_revision is distinct from 3 or p_lease is null or p_expiration is null then return false;end if;
 update pitacco_99food_sandbox.token_cache set upkeep_confirmed_lease=null,upkeep_confirmed_at=null
 where store_id=p_store and revision=p_revision and expiration_raw=p_expiration and upkeep_confirmed_lease=p_lease;
 return true;
end $close$;
revoke all on function pitacco_private.food99_close_old_overlap(uuid,integer,timestamptz,bigint) from public,anon,authenticated,service_role;
commit;
