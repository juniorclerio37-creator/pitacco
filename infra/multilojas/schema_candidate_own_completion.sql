-- #409 final own-fleet overlay: install only after canonical return,
-- sandbox dispatch, route-proof and production own-completion baseline.
-- Must run in the same disposable rehearsal transaction as schema_candidate.
create or replace function pitacco_private.food99_prod_guard_assignment(
 p_delivery uuid,p_order uuid,p_store uuid,p_courier uuid,p_lat double precision,p_lng double precision,p_due timestamptz
) returns boolean language sql security invoker set search_path='' as $assignment$
 select exists(select 1 from public.orders o
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 cross join lateral pitacco_private.marketplace_99food_action_gate_v2(o.id) p
 join pitacco_private.food99_production_actions j on j.order_id=o.id and j.store_id=o.store_id and j.action='ready' and j.state='committed' and j.provider_errno=0 and j.provider_status in (200,400,500)
 join public.couriers c on c.id=p_courier and c.store_id=o.store_id and c.active and c.fleet_type='propria'
 where o.id=p_order and o.store_id=p_store and o.created_at>=p.cutover_at and o.source='99food'
 and o.status='accepted' and o.preparation_status='ready' and o.receipt->>'logistics'='loja'
 and o.receipt->>'environment'='production' and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and p.delivery_enabled and pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
 and a.provider_order_id=o.receipt->>'external_order_id'
 and o.receipt->'provider_status'=to_jsonb(j.provider_status)
 and pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked'='false'
 and pitacco_private.control_store_order_gate(o.store_id)->>'plan_access'='ready'
 and not exists(select 1 from pitacco_private.food99_production_actions x where x.order_id=o.id and x.state<>'committed' and not (x.action='confirm' and x.state='review' and x.reserved_at is null and x.acknowledged_at is null and x.provider_status=200 and o.receipt->'provider_external_accept_reconciled'='true'::jsonb))
 and ((coalesce(pitacco_private.group_geo_valid(p_lat,p_lng),false) and (p_due>now() or (p_due is not null and not exists(select 1 from public.deliveries late_stop
 where late_stop.courier_id=p_courier and late_stop.id<>p_delivery and late_stop.status not in ('entregue','cancelada') and late_stop.capacity_released_at is null))))
 or exists(select 1 from pitacco_private.food99_manual_dispatch_permits m
 where m.delivery_id=p_delivery and m.courier_id=p_courier and m.store_id=p_store and m.transaction_id=pg_catalog.txid_current())))
$assignment$;
create or replace function pitacco_private.food99_prod_own_commit_code(
 p_id uuid,p_delivery uuid,p_actor uuid,p_status integer,p_observed bigint
) returns boolean language plpgsql security invoker set search_path='' as $code$
declare j pitacco_private.food99_production_own_journal%rowtype; o public.orders%rowtype;
 d public.deliveries%rowtype; payment jsonb; stamp timestamptz;
begin
 if p_status is distinct from 600 or p_observed is null or
 p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5 then return false;end if;
 select * into j from pitacco_private.food99_production_own_journal where id=p_id;
 if not found then return false;end if;
 select * into o from public.orders where id=j.order_id and store_id=j.store_id for update;
 if not found then return false;end if;
 select * into d from public.deliveries where id=j.delivery_id and order_id=o.id and store_id=o.store_id for update;
 if not found then return false;end if;
 select * into j from pitacco_private.food99_production_own_journal where id=p_id for update;
 if j.action is distinct from 'verify_code' or j.delivery_id is distinct from p_delivery or j.actor_id is distinct from p_actor
 or d.courier_id is distinct from j.courier_id then return false;end if;
 if j.state='committed' then return d.status='entregue' and pitacco_private.food99_prod_has_delivery_proof(d.id,d.store_id,o.id,d.courier_id,d.delivery_code_verified_at);end if;
 if j.state is distinct from 'acknowledged' or j.provider_errno is distinct from 0 or j.acknowledged_at is null
 or d.status is distinct from 'retirada' or d.collected_at is null or d.arrived_at is null or d.delivery_code_verified_at is not null
 or d.requires_delivery_code is distinct from true or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or o.source is distinct from '99food' or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'ready'
 or o.receipt->>'environment' is distinct from 'production' or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or o.receipt->'is_test' is distinct from 'false'::jsonb or o.receipt->'test' is distinct from 'false'::jsonb
 or o.receipt->>'logistics' is distinct from 'loja'
 or not pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
 or o.receipt->'provider_status' is distinct from to_jsonb(j.expected_status)
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id')
 or not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.user_id=p_actor and c.fleet_type='propria' and c.active)
 or (not exists(select 1 from pitacco_private.food99_production_own_journal x where x.order_id=o.id and x.delivery_id=d.id and x.courier_id=d.courier_id and x.action='dispatch' and x.state='committed')
 and not pitacco_private.food99_prod_ready_departed(d.id,p_actor))
 or exists(select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=d.id)
 then return false;end if;
 payment:=pitacco_private.courier_payment_details(o.receipt,o.gross);
 if not pitacco_private.marketplace_99food_payment_ready_v2(o.receipt,o.gross,d.courier_id) then return false;end if;
 stamp:=clock_timestamp();
 update pitacco_private.food99_production_own_journal set state='committed',provider_status=600,resolved_at=stamp where id=j.id;
 update public.orders set preparation_status='completed',
 receipt=receipt||jsonb_build_object('provider_status',600,'provider_code_verified_at',stamp) where id=o.id;
 -- Existing completion/pay triggers run normally. Never post a separate payout.
 update public.deliveries set status='entregue',delivery_code_verified_at=stamp,updated_at=stamp where id=d.id;
 if d.batch_id is not null then
  perform 1 from public.delivery_batches b where b.id=d.batch_id and b.store_id=d.store_id and b.courier_id=d.courier_id for update;
  if not found then raise exception '99FOOD_PRODUCTION_ROUTE_SCOPE';end if;
  update public.delivery_batches b set completed_at=stamp where b.id=d.batch_id and b.completed_at is null
  and not exists(select 1 from public.deliveries x where x.batch_id=b.id and x.status not in ('entregue','cancelada'));
 end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(o.store_id,o.id,p_actor,'99food_production_code_verified',jsonb_build_object('delivery',d.id,'journal_id',j.id,'provider_status',600));
 return true;
end $code$;
revoke all on function pitacco_private.food99_prod_guard_assignment(uuid,uuid,uuid,uuid,double precision,double precision,timestamptz),pitacco_private.food99_prod_own_commit_code(uuid,uuid,uuid,integer,bigint) from public,anon,authenticated,service_role;


-- Secondary-only equivalent of production food99_own_delivery_deadline
-- (operator export 2026-12-16). Do not replace the legacy trigger.
-- Prefer a persisted provider deadline; otherwise use the same 35-minute
-- default anchored to order creation, never extend it on retries.
create function pitacco_private.marketplace_99food_own_deadline_v2()
returns trigger language plpgsql security definer set search_path='' as $deadline$
declare o public.orders%rowtype; due timestamptz;
begin
 if new.deliver_by is not null or new.source is distinct from '99food'
 or new.logistics_provider is distinct from 'loja' then return new;end if;
 select p.* into o from public.orders p
 join pitacco_private.marketplace_order_identity_v2 x on x.order_id=p.id and x.store_id=p.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 and a.provider_order_id=p.receipt->>'external_order_id'
 where p.id=new.order_id and p.store_id=new.store_id and p.source='99food'
 and x.provider='99food' and x.environment='production'
 and p.receipt->>'marketplace_connection_id'=x.connection_id::text
 and p.receipt->>'environment'='production' and p.receipt->>'logistics'='loja'
 and p.receipt->'provider_sandbox'='false'::jsonb and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb
 and pitacco_private.marketplace_99food_persisted_scope_v2(p.id,p.store_id);
 if not found then return new;end if;
 if nullif(o.receipt#>>'{delivery_eta,latest_at}','') is not null then
  begin due:=(o.receipt#>>'{delivery_eta,latest_at}')::timestamptz;
  exception when invalid_datetime_format or datetime_field_overflow then due:=null;end;
 end if;
 new.deliver_by:=coalesce(due,o.created_at+interval '35 minutes');
 return new;
end $deadline$;
revoke all on function pitacco_private.marketplace_99food_own_deadline_v2() from public,anon,authenticated,service_role;
create trigger aaa_marketplace_99food_own_deadline_v2
before insert or update on public.deliveries
for each row execute function pitacco_private.marketplace_99food_own_deadline_v2();
