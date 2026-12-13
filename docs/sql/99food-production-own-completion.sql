-- Staged: positive provider PIN acknowledgement plus fresh official 600.
-- Install after own journal and existing sandbox/route-proof overlays.
begin;
create or replace function pitacco_private.food99_prod_has_delivery_proof(
 p_delivery uuid,p_store uuid,p_order uuid,p_courier uuid,p_stamp timestamptz
) returns boolean language sql stable security invoker set search_path='' as $proof$
 select exists(select 1 from pitacco_private.food99_production_own_journal j
 join public.orders o on o.id=j.order_id and o.store_id=j.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 where j.delivery_id=p_delivery and j.store_id=p_store and j.order_id=p_order and j.courier_id=p_courier
 and j.action='verify_code' and j.state='committed' and j.provider_errno=0 and j.provider_status=600
 and j.acknowledged_at is not null and j.resolved_at=p_stamp
 and o.source='99food' and o.receipt->>'environment'='production'
 and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb
 and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->>'logistics'='loja'
 and o.receipt->>'external_order_id'=a.provider_order_id
 and o.receipt->'provider_status'='600'::jsonb)
$proof$;
revoke all on function pitacco_private.food99_prod_has_delivery_proof(uuid,uuid,uuid,uuid,timestamptz) from public,anon,authenticated,service_role;

-- Preserve the deployed sandbox and legacy guards; permit only exact
-- production proof as an additional evidence type, never a local timestamp.
do $patch$
declare f text; updated text; needle text:='\n[[:blank:]]*begin[[:blank:]\r]*\n';
begin
 f:=pg_get_functiondef('pitacco_private.food99_require_delivery_proof()'::regprocedure);
 if strpos(f,'food99_prod_has_delivery_proof')=0 then
  if f !~* needle then raise exception '99FOOD_PROOF_GUARD_UNEXPECTED';end if;
  updated:=regexp_replace(f,needle,E'\nbegin\n if new.source=''99food'' and new.logistics_provider=''loja'' and new.status=''entregue'' and pitacco_private.food99_prod_has_delivery_proof(new.id,new.store_id,new.order_id,new.courier_id,new.delivery_code_verified_at) then return new;end if;\n','i');
  if updated=f then raise exception '99FOOD_PROOF_GUARD_UNEXPECTED';end if;
  execute updated;
 end if;
end $patch$;

-- Production orders have a different ready journal. Keep the existing
-- sandbox guard intact for all other orders, including authorized test fleets.
create or replace function pitacco_private.food99_prod_guard_assignment(
 p_delivery uuid,p_order uuid,p_store uuid,p_courier uuid,p_lat double precision,p_lng double precision,p_due timestamptz
) returns boolean language sql security invoker set search_path='' as $assignment$
 select exists(select 1 from public.orders o
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 join pitacco_private.food99_production_pilot p on p.store_id=o.store_id and p.enabled and p.actions_enabled and p.delivery_enabled
 join pitacco_private.food99_production_actions j on j.order_id=o.id and j.store_id=o.store_id and j.action='ready' and j.state='committed' and j.provider_errno=0 and j.provider_status in (200,400,500)
 join public.couriers c on c.id=p_courier and c.store_id=o.store_id and c.active and c.fleet_type='propria'
 where o.id=p_order and o.store_id=p_store and o.created_at>=p.cutover_at and o.source='99food'
 and o.status='accepted' and o.preparation_status='ready' and o.receipt->>'logistics'='loja'
 and o.receipt->>'environment'='production' and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb and o.receipt->'provider_sandbox'='false'::jsonb
 and o.receipt->>'provider_app_id'='5764607618813790295'
 and o.receipt->>'provider_shop_id'='5764608224175853542'
 and o.receipt->>'provider_app_shop_id'=o.store_id::text
 and a.provider_order_id=o.receipt->>'external_order_id'
 and o.receipt->'provider_status'=to_jsonb(j.provider_status)
 and pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked'='false'
 and pitacco_private.control_store_order_gate(o.store_id)->>'plan_access'='ready'
 and not exists(select 1 from pitacco_private.food99_production_actions x where x.order_id=o.id and x.state<>'committed')
 and ((coalesce(pitacco_private.group_geo_valid(p_lat,p_lng),false) and p_due>now())
 or exists(select 1 from pitacco_private.food99_manual_dispatch_permits m
 where m.delivery_id=p_delivery and m.courier_id=p_courier and m.store_id=p_store and m.transaction_id=pg_catalog.txid_current())))
$assignment$;
revoke all on function pitacco_private.food99_prod_guard_assignment(uuid,uuid,uuid,uuid,double precision,double precision,timestamptz) from public,anon,authenticated,service_role;
do $patch$
declare f text; updated text; needle text:='\n[[:blank:]]*begin[[:blank:]\r]*\n';
begin
 f:=pg_get_functiondef('pitacco_private.food99_guard_dispatch()'::regprocedure);
 if strpos(f,'food99_prod_guard_assignment')=0 then
  if f !~* needle then raise exception '99FOOD_DISPATCH_GUARD_UNEXPECTED';end if;
  updated:=regexp_replace(f,needle,E'\nbegin\n if new.source=''99food'' and new.logistics_provider=''loja'' and exists(select 1 from public.orders o where o.id=new.order_id and o.store_id=new.store_id and o.source=''99food'' and o.receipt->>''environment''=''production'') then\n  if new.courier_id is null or new.status in (''entregue'',''cancelada'') then return new;end if;\n  if tg_op=''UPDATE'' then\n   if old.courier_id is not distinct from new.courier_id and old.status is distinct from ''pendente'' then return new;end if;\n  end if;\n  if pitacco_private.food99_prod_guard_assignment(new.id,new.order_id,new.store_id,new.courier_id,new.latitude,new.longitude,new.deliver_by) is distinct from true then raise exception ''99FOOD_PRODUCTION_ASSIGNMENT_BLOCKED'' using errcode=''23514'';end if;\n  return new;\n end if;\n','i');
  if updated=f then raise exception '99FOOD_DISPATCH_GUARD_UNEXPECTED';end if;
  execute updated;
 end if;
end $patch$;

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
 or o.receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or o.receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or o.receipt->>'provider_app_shop_id' is distinct from o.store_id::text
 or o.receipt->'provider_status' is distinct from to_jsonb(j.expected_status)
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id')
 or not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.user_id=p_actor and c.fleet_type='propria' and c.active)
 or (not exists(select 1 from pitacco_private.food99_production_own_journal x where x.order_id=o.id and x.delivery_id=d.id and x.courier_id=d.courier_id and x.action='dispatch' and x.state='committed')
 and not pitacco_private.food99_prod_ready_departed(d.id,p_actor))
 or exists(select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=d.id)
 then return false;end if;
 payment:=pitacco_private.courier_payment_details(o.receipt,o.gross);
 if payment->>'state' is distinct from 'paid' or payment->>'received_by_courier' is distinct from 'true'
 or o.receipt->'courier_collection'->>'courier_id' is distinct from d.courier_id::text then return false;end if;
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
revoke all on function pitacco_private.food99_prod_own_commit_code(uuid,uuid,uuid,integer,bigint) from public,anon,authenticated,service_role;
commit;
