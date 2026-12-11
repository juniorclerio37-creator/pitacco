-- Trusted read-only provider reconciliation, with no cancellation POST.
begin;
alter table pitacco_private.food99_cancellation_proofs add column official_read_at timestamptz;
do $constraint$
declare n text;
begin
 select conname into strict n from pg_constraint where conrelid='pitacco_private.food99_cancellation_proofs'::regclass and contype='c'
 and pg_get_constraintdef(oid) like '%inbox_id%journal_id%';
 execute format('alter table pitacco_private.food99_cancellation_proofs drop constraint %I',n);
end $constraint$;
alter table pitacco_private.food99_cancellation_proofs add check(num_nonnulls(inbox_id,journal_id,official_read_at)=1);
alter table pitacco_private.food99_action_journal drop constraint food99_action_journal_state_check;
alter table pitacco_private.food99_action_journal add check(state in ('reserved','api_acknowledged','unconfirmed','rejected_or_uncertain','invalid_code','committed','superseded_cancelled'));
alter table pitacco_private.food99_preparation_requests drop constraint food99_preparation_requests_state_check;
alter table pitacco_private.food99_preparation_requests add check(state in ('queued','claimed','confirmed','review','cancelled_externally'));
create or replace function pitacco_private.food99_reconcile_official_cancel(
 p_store uuid,p_order uuid,p_request uuid,p_external text,p_expected integer,p_status integer,p_observed timestamptz
) returns jsonb language plpgsql security invoker set search_path='' as $cancel$
declare o public.orders%rowtype; collected_ids uuid[];
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_observed is null or p_observed not between clock_timestamp()-interval '30 seconds' and clock_timestamp()+interval '5 seconds'
 or not exists(select 1 from pitacco_99food_sandbox.account a join pitacco_99food_sandbox.enrollment e using(store_id)
 where a.store_id=p_store and a.app_id='5764607563784521776' and a.shop_id='5764620088700830453'
 and a.app_shop_id='10001' and a.revision=3)
 or p_expected is null or p_expected not in (100,200,400,500)
 or p_status is null or p_status not in (901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return jsonb_build_object('status','review');end if;
 select * into o from public.orders where id=p_order and store_id=p_store for update;
 if not found or o.source is distinct from '99food' or o.request_id is distinct from p_request
 or o.receipt->>'external_order_id' is distinct from p_external or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->'is_test' is distinct from 'true'::jsonb or o.receipt->'test' is distinct from 'true'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb or o.receipt->>'environment' is distinct from 'sandbox'
 then return jsonb_build_object('status','review');end if;
 if exists(select 1 from pitacco_private.food99_cancellation_proofs p where p.order_id=o.id and p.store_id=p_store
 and p.provider_order_id=p_external and p.provider_status=p_status) and o.status='cancelled'
 then return jsonb_build_object('status','duplicate');end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' is distinct from to_jsonb(p_expected)
 or exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=o.id
 and j.state in ('reserved','api_acknowledged') and greatest(j.created_at,coalesce(j.acknowledged_at,j.created_at))>clock_timestamp()-interval '2 minutes')
 then return jsonb_build_object('status','review');end if;
 perform 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id order by d.id for update;
 if exists(select 1 from public.deliveries d where d.order_id=o.id and
 (d.store_id is distinct from o.store_id or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status='entregue' or d.delivery_code_verified_at is not null
 or (d.collected_at is not null and not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria'))))
 then return jsonb_build_object('status','review');end if;
 select coalesce(array_agg(d.id),'{}'::uuid[]) into collected_ids
 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.collected_at is not null;
 insert into pitacco_private.food99_cancellation_proofs(order_id,store_id,provider_order_id,provider_status,official_read_at)
 values(o.id,o.store_id,p_external,p_status,p_observed);
 -- Terminal provider evidence supersedes unresolved actions without pretending they succeeded.
 update pitacco_private.food99_action_journal set state='superseded_cancelled',provider_status=p_status
 where order_id=o.id and store_id=o.store_id and state not in ('committed','invalid_code','superseded_cancelled');
 update pitacco_private.food99_preparation_requests set state='cancelled_externally',resolved_at=clock_timestamp()
 where order_id=o.id and store_id=o.store_id and state in ('queued','claimed','review');
 -- The existing order cancellation, own return and push triggers handle the
 -- physical package. Ensure their effects are present before committing.
 update public.orders set status='cancelled',
 receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_cancel_confirmed_at',clock_timestamp(),'provider_refund_review_required',true)
 where id=o.id;
 update public.deliveries set status='cancelada',updated_at=clock_timestamp()
 where order_id=o.id and store_id=o.store_id and status not in ('entregue','cancelada');
 if exists(select 1 from unnest(collected_ids) x(id) where not exists(
 select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=x.id and r.order_id=o.id and r.store_id=o.store_id
 and r.reason='customer_cancelled' and r.state in ('returning','at_store','received')))
 then raise exception '99FOOD_RETURN_NOT_PRESERVED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(o.store_id,o.id,'99food_sandbox_cancel_confirmed',jsonb_build_object('official_read_at',p_observed,'provider_status',p_status,'refund_review_required',true));
 return jsonb_build_object('status','cancelled');
end $cancel$;

revoke all on function pitacco_private.food99_reconcile_official_cancel(uuid,uuid,uuid,text,integer,integer,timestamptz) from public,anon,authenticated,service_role;

-- A manager can see the state of a request, not change it or see credentials.
create or replace function public.pitacco_99food_cancel_status(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $status$
declare o public.orders%rowtype; r text;
begin
 select * into o from public.orders where id=p_order;
 if not found or auth.uid() is null or not public.is_store_manager(o.store_id)
 or o.source is distinct from '99food' or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb
 or o.receipt->>'environment' is distinct from 'sandbox' then raise exception 'Pedido indisponível' using errcode='42501';end if;
 if o.status='cancelled' and exists(select 1 from pitacco_private.food99_cancellation_proofs where order_id=o.id and store_id=o.store_id)
 then return jsonb_build_object('status','confirmed');end if;
 select state into r from pitacco_private.food99_preparation_requests where order_id=o.id and store_id=o.store_id and action='cancel';
 return jsonb_build_object('status',coalesce(r,'not_requested'));
end $status$;
revoke all on function public.pitacco_99food_cancel_status(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99food_cancel_status(uuid) to authenticated;

-- Populate only genuine provider facts on the unassigned delivery. The existing
-- dispatcher remains authoritative and does not group without valid geography.
create or replace function pitacco_private.food99_apply_dispatch_facts(
 p_store uuid,p_order uuid,p_request uuid,p_external text,p_expected integer,p_facts jsonb
) returns jsonb language plpgsql security invoker set search_path='' as $facts$
declare o public.orders%rowtype; lat double precision; lng double precision; due timestamptz;
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or not exists(select 1 from pitacco_99food_sandbox.account a join pitacco_99food_sandbox.enrollment e using(store_id)
 where a.store_id=p_store and a.app_id='5764607563784521776' and a.shop_id='5764620088700830453' and a.app_shop_id='10001' and a.revision=3)
 then return jsonb_build_object('status','review');end if;
 select * into o from public.orders where id=p_order and store_id=p_store for update;
 if not found or o.source is distinct from '99food' or o.request_id is distinct from p_request
 or o.receipt->>'external_order_id' is distinct from p_external or o.receipt->'provider_status' is distinct from to_jsonb(p_expected)
 or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb or o.receipt->'is_test' is distinct from 'true'::jsonb
 or o.receipt->'test' is distinct from 'true'::jsonb or o.receipt->>'environment' is distinct from 'sandbox'
 or o.receipt->>'logistics' is distinct from 'loja' or o.status not in ('pending','accepted') or o.preparation_status='completed'
 then return jsonb_build_object('status','review');end if;
 if jsonb_typeof(p_facts->'latitude')='number' and jsonb_typeof(p_facts->'longitude')='number' then
  lat:=(p_facts->>'latitude')::double precision;lng:=(p_facts->>'longitude')::double precision;
  if not pitacco_private.group_geo_valid(lat,lng) then lat:=null;lng:=null;end if;
 end if;
 if p_facts->>'deliver_by' is not null then
  due:=(p_facts->>'deliver_by')::timestamptz;
  if due<=now() or due>now()+interval '24 hours' then due:=null;end if;
 end if;
 if lat is not null or due is not null then
  update public.orders set receipt=receipt||jsonb_build_object('provider_dispatch',
   coalesce(receipt->'provider_dispatch','{}'::jsonb)||jsonb_strip_nulls(jsonb_build_object('latitude',lat,'longitude',lng,'deliver_by',due,'coordinate_type',p_facts->>'coordinate_type')))
  where id=o.id and (receipt->'provider_dispatch') is distinct from
   (coalesce(receipt->'provider_dispatch','{}'::jsonb)||jsonb_strip_nulls(jsonb_build_object('latitude',lat,'longitude',lng,'deliver_by',due,'coordinate_type',p_facts->>'coordinate_type')));
  update public.deliveries set latitude=case when latitude is null or longitude is null then lat else latitude end,
   longitude=case when latitude is null or longitude is null then lng else longitude end,deliver_by=coalesce(deliver_by,due)
  where order_id=o.id and store_id=o.store_id and source='99food' and logistics_provider='loja'
   and status='pendente' and courier_id is null
   and ((lat is not null and (latitude is null or longitude is null)) or (due is not null and deliver_by is null));
 end if;
 return jsonb_build_object('status','active','coordinates_available',lat is not null,'deadline_available',due is not null);
end $facts$;
revoke all on function pitacco_private.food99_apply_dispatch_facts(uuid,uuid,uuid,text,integer,jsonb) from public,anon,authenticated,service_role;

create or replace function pitacco_private.food99_copy_dispatch_facts()
returns trigger language plpgsql security definer set search_path='' as $copy$
declare f jsonb; lat double precision; lng double precision; due timestamptz;
begin
 if new.source is distinct from '99food' or new.logistics_provider is distinct from 'loja' then return new;end if;
 select receipt->'provider_dispatch' into f from public.orders where id=new.order_id and store_id=new.store_id
 and source='99food' and receipt->'provider_sandbox'='true'::jsonb and receipt->'is_test'='true'::jsonb
 and receipt->'test'='true'::jsonb and receipt->>'environment'='sandbox';
 if jsonb_typeof(f->'latitude')='number' and jsonb_typeof(f->'longitude')='number' then
  lat:=(f->>'latitude')::double precision;lng:=(f->>'longitude')::double precision;
  if pitacco_private.group_geo_valid(lat,lng) and (new.latitude is null or new.longitude is null) then new.latitude:=lat;new.longitude:=lng;end if;
 end if;
 if new.deliver_by is null and f->>'deliver_by' is not null then
  due:=(f->>'deliver_by')::timestamptz;
  if due>now() and due<=now()+interval '24 hours' then new.deliver_by:=due;end if;
 end if;
 return new;
end $copy$;
revoke all on function pitacco_private.food99_copy_dispatch_facts() from public,anon,authenticated,service_role;
create trigger food99_copy_dispatch_facts before insert on public.deliveries for each row execute function pitacco_private.food99_copy_dispatch_facts();

notify pgrst,'reload schema';
commit;
