-- Staged only. Extend the SAME external action journal used by cancel/PIN
-- and token renewal; never create a separate independent mutation lock.
-- Requires departure intents, local readiness and compatibility overlays.
begin;
do $constraints$
declare a text; e text;
begin
 select conname into strict a from pg_constraint where conrelid='pitacco_private.food99_action_journal'::regclass and contype='c'
 and pg_get_constraintdef(oid) like '%action%' and pg_get_constraintdef(oid) like '%confirm%' and pg_get_constraintdef(oid) like '%ready%'
 and pg_get_constraintdef(oid) like '%cancel%' and pg_get_constraintdef(oid) not like '%expected_status%';
 select conname into strict e from pg_constraint where conrelid='pitacco_private.food99_action_journal'::regclass and contype='c'
 and pg_get_constraintdef(oid) like '%expected_status%' and pg_get_constraintdef(oid) like '%confirm%' and pg_get_constraintdef(oid) like '%cancel%';
 execute format('alter table pitacco_private.food99_action_journal drop constraint %I',a);
 execute format('alter table pitacco_private.food99_action_journal drop constraint %I',e);
end $constraints$;
alter table pitacco_private.food99_action_journal add check(action in ('confirm','ready','verify_code','cancel','dispatch'));
alter table pitacco_private.food99_action_journal add check(
 (action='confirm' and expected_status=100) or (action='ready' and expected_status=200)
 or (action='verify_code' and expected_status in (400,500))
 or (action='cancel' and expected_status in (100,200,400,500) and actor_id is not null)
 or (action='dispatch' and expected_status=200 and actor_id is not null));
alter table pitacco_private.food99_departure_intents add column journal_id uuid unique references pitacco_private.food99_action_journal(id);

-- No public grants. A trusted worker claims only a current enrolled intent;
-- no automatic re-claim after a crash. Claim is NOT permission to send.
create or replace function pitacco_private.food99_claim_departure(p_store uuid)
returns jsonb language plpgsql security invoker set search_path='' as $claim$
declare i pitacco_private.food99_departure_intents%rowtype;
begin
 if not exists(select 1 from pitacco_private.food99_departure_pilots p where p.store_id=p_store and p.enabled) then return null;end if;
 select x.* into i from pitacco_private.food99_departure_intents x
 join public.orders o on o.id=x.order_id and o.store_id=x.store_id
 where x.store_id=p_store and x.state='queued' and x.journal_id is null
 and o.status='accepted' and o.receipt->'provider_status'='200'::jsonb
 and not exists(select 1 from pitacco_private.food99_preparation_requests q where q.order_id=o.id and q.action='cancel' and q.state in ('queued','claimed','review'))
 order by x.created_at,x.id limit 1 for update of x skip locked;
 if not found then return null;end if;
 update pitacco_private.food99_departure_intents set state='claimed',claimed_at=clock_timestamp() where id=i.id;
 return jsonb_build_object('id',i.id,'store_id',i.store_id,'order_id',i.order_id,'delivery_id',i.delivery_id,'actor_id',i.actor_id,'external_order_id',i.external_order_id);
end $claim$;

-- The trusted caller verifies fresh official 200 and exact scoped credentials.
-- Journal insertion uses the existing token guard, including its shared lock.
create or replace function pitacco_private.food99_reserve_departure(
 p_intent uuid,p_delivery uuid,p_actor uuid,p_external text,p_expected integer
) returns uuid language plpgsql security invoker set search_path='' as $reserve$
declare i pitacco_private.food99_departure_intents%rowtype; o public.orders%rowtype; d public.deliveries%rowtype; j uuid;
begin
 if p_expected is distinct from 200 or p_actor is null then return null;end if;
 select * into i from pitacco_private.food99_departure_intents where id=p_intent;
 if not found then return null;end if;
 select * into o from public.orders where id=i.order_id and store_id=i.store_id for update;
 if not found then return null;end if;
 select * into i from pitacco_private.food99_departure_intents where id=p_intent for update;
 if i.state is distinct from 'claimed' or i.journal_id is not null or i.delivery_id is distinct from p_delivery
 or i.actor_id is distinct from p_actor or i.external_order_id is distinct from p_external
 or i.request_id is distinct from o.request_id or i.external_order_id is distinct from o.receipt->>'external_order_id'
 or not pitacco_private.food99_has_local_ready(i.store_id,i.order_id)
 or not exists(select 1 from pitacco_private.food99_departure_pilots p where p.store_id=i.store_id and p.enabled and o.created_at>=p.cutover_at)
 or pitacco_private.control_store_order_gate(i.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(i.store_id)->>'plan_access' is distinct from 'ready'
 or exists(select 1 from pitacco_private.food99_preparation_requests q where q.order_id=o.id and q.action='cancel' and q.state in ('queued','claimed','review'))
 or exists(select 1 from pitacco_private.food99_action_journal x where x.order_id=o.id and x.state not in ('committed','invalid_code','superseded_cancelled'))
 then return null;end if;
 select * into d from public.deliveries where id=i.delivery_id and order_id=o.id and store_id=o.store_id for update;
 if not found or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status is distinct from 'retirada' or d.collected_at is null or d.courier_id is distinct from i.courier_id
 or not exists(select 1 from public.couriers c join auth.users u on u.id=c.user_id
 where c.id=i.courier_id and (c.store_id=i.store_id or public.pitacco_courier_test_access(c.id,i.store_id)) and c.user_id=i.actor_id and c.active and c.fleet_type='propria'
 and (u.banned_until is null or u.banned_until<=now()))
 or (d.batch_id is not null and not exists(select 1 from public.delivery_batches b where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id and b.departed_at is not null and b.completed_at is null))
 then return null;end if;
 insert into pitacco_private.food99_action_journal(store_id,order_id,request_id,provider_order_id,actor_id,action,expected_status)
 values(i.store_id,i.order_id,i.request_id,i.external_order_id,i.actor_id,'dispatch',200)
 on conflict do nothing returning id into j;
 if j is null then return null;end if;
 update pitacco_private.food99_departure_intents set journal_id=j where id=i.id;
 return j;
end $reserve$;

-- Only acknowledged dispatch + fresh authenticated 400/500 can commit.
-- Never mark actual arrival or completion; those are separate facts.
create or replace function pitacco_private.food99_commit_departure(p_journal uuid,p_delivery uuid,p_status integer)
returns boolean language plpgsql security invoker set search_path='' as $commit$
declare i pitacco_private.food99_departure_intents%rowtype; o public.orders%rowtype; d public.deliveries%rowtype; j pitacco_private.food99_action_journal%rowtype;
begin
 if p_status is null or p_status not in (400,500) then return false;end if;
 select * into i from pitacco_private.food99_departure_intents where journal_id=p_journal and delivery_id=p_delivery;
 if not found then return false;end if;
 select * into o from public.orders where id=i.order_id and store_id=i.store_id for update;
 if not found then return false;end if;
 select * into i from pitacco_private.food99_departure_intents where id=i.id for update;
 if i.state not in ('claimed','review') or i.journal_id is distinct from p_journal or not pitacco_private.food99_has_local_ready(i.store_id,i.order_id) then return false;end if;
 select * into d from public.deliveries where id=p_delivery and order_id=o.id and store_id=o.store_id for update;
 if not found or d.status is distinct from 'retirada' or d.collected_at is null or d.courier_id is distinct from i.courier_id
 or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja' then return false;end if;
 select * into j from pitacco_private.food99_action_journal where id=p_journal for update;
 if not found or j.action is distinct from 'dispatch' or j.state is distinct from 'api_acknowledged'
 or j.provider_errno is distinct from 0 or j.acknowledged_at is null or j.expected_status is distinct from 200
 or j.order_id is distinct from i.order_id or j.store_id is distinct from i.store_id or j.request_id is distinct from i.request_id
 or j.provider_order_id is distinct from i.external_order_id or j.actor_id is distinct from i.actor_id then return false;end if;
 update public.orders set receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_dispatch_confirmed_at',clock_timestamp())
 where id=o.id;
 update pitacco_private.food99_action_journal set state='committed',provider_status=p_status,committed_at=clock_timestamp() where id=j.id;
 update pitacco_private.food99_departure_intents set state='confirmed',resolved_at=clock_timestamp() where id=i.id;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(i.store_id,i.order_id,i.actor_id,'99food_dispatch_confirmed',jsonb_build_object('delivery',i.delivery_id,'journal_id',j.id,'provider_status',p_status));
 return true;
end $commit$;

-- Terminal cancellation makes any queued/review intent ineligible.
create or replace function pitacco_private.food99_cancel_departure_intent()
returns trigger language plpgsql security definer set search_path='' as $cancel$
begin
 if new.source='99food' and new.status='cancelled' and old.status is distinct from new.status then
  update pitacco_private.food99_departure_intents set state='cancelled',resolved_at=clock_timestamp()
  where order_id=new.id and store_id=new.store_id and state in ('queued','claimed','review');
 end if;
 return new;
end $cancel$;
create trigger food99_cancel_departure_intent after update of status on public.orders for each row execute function pitacco_private.food99_cancel_departure_intent();
revoke all on function pitacco_private.food99_claim_departure(uuid),
 pitacco_private.food99_reserve_departure(uuid,uuid,uuid,text,integer),
 pitacco_private.food99_commit_departure(uuid,uuid,integer),
 pitacco_private.food99_cancel_departure_intent()
 from public,anon,authenticated,service_role;
commit;
