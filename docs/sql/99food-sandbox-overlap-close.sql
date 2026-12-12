-- In-flight rotation: revoke only the usable OLD cache proof for the
-- exact lease. Never delete an auth gate or overwrite the new credential.
begin;
create or replace function pitacco_private.food99_close_old_overlap(
 p_store uuid,p_revision integer,p_lease timestamptz,p_expiration bigint
) returns boolean language plpgsql volatile security invoker set search_path='' as $close$
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_revision is distinct from 3 or p_lease is null or p_expiration is null then return false;end if;
 perform pg_advisory_xact_lock(995600,353);
 update pitacco_99food_sandbox.token_cache set upkeep_confirmed_lease=null,upkeep_confirmed_at=null
 where store_id=p_store and revision=p_revision and expiration_raw=p_expiration and upkeep_confirmed_lease=p_lease;
 return true;
end $close$;
revoke all on function pitacco_private.food99_close_old_overlap(uuid,integer,timestamptz,bigint) from public,anon,authenticated,service_role;
-- Serialize cache replacement with the bound PIN reservation and gate.
do $lock$
declare d text; anchor text:=' perform 1 from pitacco_99food_sandbox.account where store_id=p_store';
begin
 d:=pg_get_functiondef('pitacco_private.food99_commit_token_upkeep(uuid,text,text,text,integer,timestamptz,text,bigint)'::regprocedure);
 if strpos(d,'perform pg_advisory_xact_lock(995600,353);')=0 then
  if length(d)-length(replace(d,anchor,''))<>length(anchor) then raise exception '99FOOD_CACHE_COMMIT_UNKNOWN_REVISION';end if;
  execute replace(d,anchor,' perform pg_advisory_xact_lock(995600,353);'||chr(10)||anchor);
 end if;
end $lock$;
commit;
