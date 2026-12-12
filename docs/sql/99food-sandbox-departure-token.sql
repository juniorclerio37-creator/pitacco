-- Staged: same exact cache/lease proof as verified PIN, no new credentials.
-- Apply after the existing token-upkeep, PIN credential and departure journal.
begin;
create or replace function pitacco_private.food99_reserve_departure_bound(
 p_store uuid,p_intent uuid,p_delivery uuid,p_actor uuid,p_external text,p_expected integer,
 p_app text,p_shop text,p_app_shop text,p_revision integer,p_fingerprint text,p_expiration bigint
) returns jsonb language plpgsql volatile security invoker set search_path='' as $bound$
declare j uuid;
begin
 if current_setting('transaction_isolation') is distinct from 'read committed'
 or p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_app is distinct from '5764607563784521776' or p_shop is distinct from '5764620088700830453'
 or p_app_shop is distinct from '10001' or p_revision is distinct from 3
 or p_fingerprint is null or p_fingerprint !~ '^[a-f0-9]{32}$' or p_expiration is null
 then return jsonb_build_object('token_unavailable',true);end if;
 if not pg_try_advisory_xact_lock(995600,353) then return jsonb_build_object('token_unavailable',true);end if;
 if not exists(
 select 1 from pitacco_99food_sandbox.token_cache t join pitacco_99food_sandbox.account a using(store_id,revision)
 where t.store_id=p_store and a.enabled and a.app_id=p_app and a.shop_id=p_shop and a.app_shop_id=p_app_shop
 and t.revision=p_revision and md5(t.token_cipher)=p_fingerprint and t.expiration_raw=p_expiration
 and t.expiration_raw>extract(epoch from clock_timestamp())+30
 and exists(select 1 from pitacco_99food_sandbox.enrollment e where e.store_id=a.store_id)
 and not exists(select 1 from pitacco_99food_sandbox.token_gate g where g.app_id=p_app and g.reserved_until>clock_timestamp()
 and not coalesce(g.operation in ('get','refresh') and g.reserved_until=t.upkeep_confirmed_lease and t.upkeep_confirmed_at is not null and t.updated_at=t.upkeep_confirmed_at,false))
 ) then return jsonb_build_object('token_unavailable',true);end if;
 if not exists(select 1 from pitacco_private.food99_departure_intents i where i.id=p_intent and i.store_id=p_store and i.delivery_id=p_delivery and i.actor_id=p_actor and i.external_order_id=p_external) then return jsonb_build_object('id',null);end if;
 j:=pitacco_private.food99_reserve_departure(p_intent,p_delivery,p_actor,p_external,p_expected);
 return jsonb_build_object('id',j);
end $bound$;
revoke all on function pitacco_private.food99_reserve_departure_bound(uuid,uuid,uuid,uuid,text,integer,text,text,text,integer,text,bigint) from public,anon,authenticated,service_role;

-- Only the worker that knows it never obtained a reservation may requeue.
-- DB ambiguity, existing journals and post-send failures never requeue.
create or replace function pitacco_private.food99_retry_unsent_departure(p_intent uuid)
returns boolean language plpgsql security invoker set search_path='' as $retry$
declare i pitacco_private.food99_departure_intents%rowtype; o public.orders%rowtype;
begin
 select * into i from pitacco_private.food99_departure_intents where id=p_intent;
 if not found then return false;end if;
 select * into o from public.orders where id=i.order_id and store_id=i.store_id for update;
 if not found then return false;end if;
 select * into i from pitacco_private.food99_departure_intents where id=p_intent for update;
 if i.state is distinct from 'claimed' or i.journal_id is not null
 or not pitacco_private.food99_has_local_ready(i.store_id,i.order_id)
 or exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=i.order_id and j.action='dispatch')
 or not exists(select 1 from pitacco_private.food99_departure_pilots p where p.store_id=i.store_id and p.enabled and o.created_at>=p.cutover_at)
 then return false;end if;
 update pitacco_private.food99_departure_intents set state='queued',claimed_at=null where id=p_intent;
 return found;
end $retry$;
revoke all on function pitacco_private.food99_retry_unsent_departure(uuid) from public,anon,authenticated,service_role;
commit;
