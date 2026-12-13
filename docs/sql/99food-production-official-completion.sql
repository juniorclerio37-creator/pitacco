-- Official terminal GET is separate from a local PIN acknowledgement.
-- Scope: admitted production own delivery, trusted VPS postgres operator only.
begin;
set local lock_timeout='4s';
create table if not exists pitacco_private.food99_prod_external_completion (
 delivery_id uuid primary key references public.deliveries(id),
 order_id uuid not null unique references public.orders(id),
 store_id uuid not null, request_id uuid not null, courier_id uuid,
 provider_order_id text not null check(provider_order_id ~ '^[1-9][0-9]{0,18}$'),
 observed_at timestamptz not null,
 recorded_at timestamptz not null default clock_timestamp(),
 provider_status integer not null check(provider_status=600)
);
alter table pitacco_private.food99_prod_external_completion enable row level security;
revoke all on pitacco_private.food99_prod_external_completion from public,anon,authenticated,service_role;
create or replace function pitacco_private.food99_prod_has_external_completion(p_delivery uuid,p_store uuid,p_order uuid,p_courier uuid)
returns boolean language sql stable security invoker set search_path='' as $proof$
 select exists(select 1 from pitacco_private.food99_prod_external_completion e
 join public.orders o on o.id=e.order_id and o.store_id=e.store_id and o.request_id=e.request_id
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id and a.provider_order_id=e.provider_order_id
 where e.delivery_id=p_delivery and e.store_id=p_store and e.order_id=p_order
 and e.courier_id is not distinct from p_courier and e.provider_status=600
 and o.source='99food' and o.receipt->>'environment'='production'
 and o.receipt->>'logistics'='loja' and o.receipt->>'external_order_id'=e.provider_order_id
 and o.receipt->'provider_status'='600'::jsonb and o.preparation_status='completed'
 and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->'test'='false'::jsonb and o.receipt->'is_test'='false'::jsonb);
$proof$;
revoke all on function pitacco_private.food99_prod_has_external_completion(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
do $patch$
declare f text; patched text; sig text; needle text:='\n[[:blank:]]*begin[[:blank:]\r]*\n';
begin
 foreach sig in array array['pitacco_private.food99_require_delivery_proof()','pitacco_private.require_courier_arrival_and_proof()'] loop
  f:=pg_get_functiondef(sig::regprocedure);
  if strpos(f,'food99_prod_has_external_completion')>0 then continue;end if;
  if f !~* needle then raise exception 'PROOF_GUARD_UNEXPECTED: %',sig;end if;
  patched:=regexp_replace(f,needle,E'\nbegin\n if new.source=''99food'' and new.logistics_provider=''loja'' and new.status=''entregue'' and pitacco_private.food99_prod_has_external_completion(new.id,new.store_id,new.order_id,new.courier_id) then return new;end if;\n','i');
  if patched=f then raise exception 'PROOF_GUARD_UNCHANGED: %',sig;end if;
  execute patched;
 end loop;
end $patch$;
create or replace function pitacco_private.food99_prod_reconcile_external_completion(p_delivery uuid,p_external text,p_status integer,p_observed bigint)
returns text language plpgsql security invoker set search_path='' as $finish$
declare d public.deliveries%rowtype; o public.orders%rowtype; s uuid; oid uuid; stamp timestamptz; review_payment boolean;
begin
 if session_user<>'postgres' or current_user<>'postgres'
 or p_external is null or p_external !~ '^[1-9][0-9]{0,18}$'
 or p_status is distinct from 600 or p_observed is null
 or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5 then return 'review';end if;
 select store_id,order_id into s,oid from public.deliveries where id=p_delivery;
 if s is null or oid is null then return 'not_found';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(s::text,13));
 select * into o from public.orders where id=oid and store_id=s for update;
 if not found then return 'review';end if;
 select * into d from public.deliveries where id=p_delivery and store_id=s and order_id=oid for update;
 if not found then return 'review';end if;
 if d.status='entregue' then return 'already_completed';end if;
 if d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or o.source is distinct from '99food' or o.status is distinct from 'accepted'
 or o.preparation_status not in ('ready','completed')
 or o.receipt->>'environment' is distinct from 'production' or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->>'external_order_id' is distinct from p_external
 or o.receipt->>'provider_app_id' is distinct from '5764607618813790295'
 or o.receipt->>'provider_shop_id' is distinct from '5764608224175853542'
 or o.receipt->>'provider_app_shop_id' is distinct from s::text
 or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb or o.receipt->'is_test' is distinct from 'false'::jsonb or o.receipt->'test' is distinct from 'false'::jsonb
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=s and a.request_id=o.request_id and a.provider_order_id=p_external)
 or not ((d.status='retirada' and d.collected_at is not null and d.courier_id is not null and exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=s and c.fleet_type='propria'))
 or (d.status='pendente' and d.courier_id is null and d.collected_at is null and d.batch_id is null))
 or exists(select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=d.id)
 then return 'review';end if;
 if d.batch_id is not null then
  perform 1 from public.delivery_batches b where b.id=d.batch_id and b.store_id=s and b.courier_id=d.courier_id for update;
  if not found then return 'review';end if;
 end if;
 stamp:=clock_timestamp();
 review_payment:=pitacco_private.courier_payment_details(o.receipt,o.gross)->>'state' is distinct from 'paid';
 insert into pitacco_private.food99_prod_external_completion(delivery_id,order_id,store_id,request_id,courier_id,provider_order_id,observed_at,provider_status)
 values(d.id,o.id,s,o.request_id,d.courier_id,p_external,to_timestamp(p_observed),600);
 update public.orders set preparation_status='completed',
 receipt=receipt||jsonb_build_object('provider_status',600,'provider_external_completion_observed_at',to_timestamp(p_observed),'provider_completion_evidence','production_official_read','provider_completion_payment_review',review_payment)
 where id=o.id;
 update public.deliveries set status='entregue',updated_at=stamp where id=d.id;
 if d.batch_id is not null then
  update public.delivery_batches b set completed_at=stamp where b.id=d.batch_id and b.completed_at is null
  and not exists(select 1 from public.deliveries x where x.batch_id=b.id and x.status not in ('entregue','cancelada') and x.capacity_released_at is null);
 end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_external_completion',jsonb_build_object('delivery',d.id,'provider_status',600,'official_observed_epoch',p_observed,'local_pin_synthesized',false,'payment_review',review_payment));
 return 'completed';
end $finish$;
revoke all on function pitacco_private.food99_prod_reconcile_external_completion(uuid,text,integer,bigint) from public,anon,authenticated,service_role;
commit;
