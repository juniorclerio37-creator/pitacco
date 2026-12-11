-- Staged ADMINISTRATIVE cleanup of the 11 Dec sandbox history only.
-- Run only after a fresh authenticated provider GET confirms 600 for this exact
-- account, order and request. The trusted VPS operator supplies that evidence.
-- Never expose the routine to an HTTP client, courier, or service role.
begin;
set local lock_timeout='3s';
create table pitacco_private.food99_legacy_completion_proofs(
 order_id uuid primary key references public.orders(id),
 store_id uuid not null check(store_id='1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid),
 request_id uuid not null, provider_order_id text not null check(provider_order_id~'^[1-9][0-9]{0,18}$'),
 delivery_id uuid unique references public.deliveries(id), courier_id uuid,
 prior_status integer not null check(prior_status in (200,400)),
 official_status integer not null check(official_status=600),
 observed_at timestamptz not null,
 recorded_at timestamptz not null default clock_timestamp(),
 check((prior_status=200 and delivery_id is null and courier_id is null) or
       (prior_status=400 and delivery_id is not null and courier_id is not null))
);
alter table pitacco_private.food99_legacy_completion_proofs enable row level security;
revoke all on pitacco_private.food99_legacy_completion_proofs from public,anon,authenticated,service_role;

create function pitacco_private.food99_has_legacy_completion(p_delivery uuid,p_store uuid,p_order uuid,p_courier uuid)
returns boolean language sql stable security invoker set search_path='' as $proof$
 select exists(
 select 1 from pitacco_private.food99_legacy_completion_proofs p
 join public.orders o on o.id=p.order_id and o.store_id=p.store_id and o.request_id=p.request_id
 where p.delivery_id=p_delivery and p.store_id=p_store and p.order_id=p_order and p.courier_id=p_courier
 and p.prior_status=400 and p.official_status=600
 and o.source='99food' and o.created_at<'2026-12-11 21:34:00+00'::timestamptz
 and o.receipt->>'external_order_id'=p.provider_order_id
 and o.receipt->'provider_status'='600'::jsonb and o.receipt->>'environment'='sandbox'
 and o.receipt->'is_test'='true'::jsonb and o.receipt->'test'='true'::jsonb
 and o.receipt->'provider_sandbox'='true'::jsonb and o.receipt->>'logistics'='loja');
$proof$;
revoke all on function pitacco_private.food99_has_legacy_completion(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Preserve every existing branch of these functions. Only exact legacy proof
-- authorizes the different evidence type and suppresses test remuneration.
-- All normal PIN requirements and all other stores/sources remain unchanged.
do $patch$
declare f text; patched text; sig text; needle text:='\n[[:blank:]]*begin[[:blank:]\r]*\n';
begin
 foreach sig in array array[
 'pitacco_private.food99_require_delivery_proof()',
 'pitacco_private.require_courier_arrival_and_proof()',
 'pitacco_private.assign_courier_completion_earnings()',
 'pitacco_private.post_courier_workday_earnings()']
 loop
  f:=pg_get_functiondef(sig::regprocedure);
  if f !~* needle or strpos(f,'food99_has_legacy_completion')>0 then raise exception 'Unexpected function: %',sig;end if;
  patched:=regexp_replace(f,needle,E'\nbegin\n if new.source=''99food'' and new.logistics_provider=''loja'' and new.status=''entregue'' and new.delivery_code_verified_at is null and pitacco_private.food99_has_legacy_completion(new.id,new.store_id,new.order_id,new.courier_id) then return new;end if;\n','i');
  if patched=f then raise exception 'No patch: %',sig;end if;
  execute patched;
 end loop;
end $patch$;

-- Terminal 99Food sandbox deliveries written by the trusted code commit
-- do not go through the general transition RPC, which normally closes routes.
-- Only close the matched route when ALL its stops are terminal.
create function pitacco_private.food99_close_verified_sandbox_route()
returns trigger language plpgsql security definer set search_path='' as $route$
begin
 if new.source is distinct from '99food' or new.logistics_provider is distinct from 'loja'
 or new.store_id is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or new.status is distinct from 'entregue' or old.status='entregue' or new.batch_id is null
 or new.courier_id is null then return new;end if;
 if not exists(select 1 from public.orders o where o.id=new.order_id and o.store_id=new.store_id
 and o.source='99food' and o.receipt->'is_test'='true'::jsonb and o.receipt->'test'='true'::jsonb
 and o.receipt->'provider_sandbox'='true'::jsonb and o.receipt->>'environment'='sandbox'
 and o.receipt->>'logistics'='loja' and o.receipt->'provider_status'='600'::jsonb
 and o.preparation_status='completed') then return new;end if;
 if not (pitacco_private.food99_has_legacy_completion(new.id,new.store_id,new.order_id,new.courier_id)
 or exists(select 1 from pitacco_private.food99_delivery_proofs p
 join pitacco_private.food99_action_journal j on j.id=p.journal_id and j.state='committed' and j.provider_status=600
 where p.delivery_id=new.id and p.store_id=new.store_id and p.order_id=new.order_id
 and p.courier_id=new.courier_id and p.confirmed_at=new.delivery_code_verified_at))
 then return new;end if;
 -- The row lock serializes the last two completions; recheck all stops after it.
 perform 1 from public.delivery_batches b where b.id=new.batch_id and b.store_id=new.store_id and b.courier_id=new.courier_id for update;
 if not found then raise exception '99FOOD_SANDBOX_ROUTE_SCOPE';end if;
 update public.delivery_batches b set completed_at=clock_timestamp()
 where b.id=new.batch_id and b.store_id=new.store_id and b.courier_id=new.courier_id
 and b.completed_at is null and not exists(select 1 from public.deliveries d where d.batch_id=b.id and d.status not in ('entregue','cancelada'));
 return new;
end $route$;
revoke all on function pitacco_private.food99_close_verified_sandbox_route() from public,anon,authenticated,service_role;
create trigger food99_close_verified_sandbox_route after update of status on public.deliveries
 for each row when (old.status is distinct from new.status and new.status='entregue')
 execute function pitacco_private.food99_close_verified_sandbox_route();

create function pitacco_private.food99_reconcile_legacy_completion(
 p_store uuid,p_order uuid,p_request uuid,p_external text,p_expected integer,p_official integer,p_observed timestamptz
) returns text language plpgsql security invoker set search_path='' as $reconcile$
declare o public.orders%rowtype; d public.deliveries%rowtype; n integer; payment jsonb;
begin
 if p_store is distinct from '1481c0c6-5b87-4737-9d1a-96ae5c1615d9'::uuid
 or p_expected is null or p_expected not in (200,400) or p_official is distinct from 600
 or p_observed is null or p_observed not between clock_timestamp()-interval '30 seconds' and clock_timestamp()+interval '5 seconds'
 or exists(select 1 from pitacco_private.food99_courier_pilots where store_id=p_store and enabled)
 or not exists(select 1 from pitacco_99food_sandbox.account a join pitacco_99food_sandbox.enrollment e using(store_id)
 where a.store_id=p_store and a.app_id='5764607563784521776' and a.shop_id='5764620088700830453' and a.app_shop_id='10001' and a.revision=3)
 then return 'review';end if;
 select * into o from public.orders where id=p_order and store_id=p_store for update;
 if not found or o.source is distinct from '99food' or o.request_id is distinct from p_request
 or o.created_at>='2026-12-11 21:34:00+00'::timestamptz or o.receipt->>'external_order_id' is distinct from p_external
 or o.receipt->'is_test' is distinct from 'true'::jsonb or o.receipt->'test' is distinct from 'true'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb or o.receipt->>'environment' is distinct from 'sandbox'
 or o.receipt->>'logistics' is distinct from 'loja' then return 'review';end if;
 if exists(select 1 from pitacco_private.food99_legacy_completion_proofs p where p.order_id=o.id)
 then return 'duplicate';end if;
 if o.status is distinct from 'accepted' or o.receipt->'provider_status' is distinct from to_jsonb(p_expected)
 or not ((p_expected=200 and o.preparation_status='preparing') or (p_expected=400 and o.preparation_status='ready'))
 or exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=o.id and (j.action='verify_code' or j.state not in ('committed','invalid_code','superseded_cancelled')))
 or exists(select 1 from pitacco_private.food99_preparation_requests r where r.order_id=o.id and r.state in ('queued','claimed','review'))
 then return 'review';end if;
 perform 1 from public.deliveries where order_id=o.id order by id for update;
 select count(*) into n from public.deliveries where order_id=o.id;
 if p_expected=200 then
  if n<>0 then return 'review';end if;
 else
  if n<>1 then return 'review';end if;
  select * into d from public.deliveries where order_id=o.id;
  payment:=pitacco_private.courier_payment_details(o.receipt,o.gross);
  if d.store_id is distinct from o.store_id or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
   or d.status is distinct from 'retirada' or d.courier_id is null or d.arrived_at is null or d.collected_at is null
   or d.delivery_code_verified_at is not null or d.courier_payment is distinct from 0::numeric
   or payment->>'state' is distinct from 'paid' or payment->>'received_by_courier' is distinct from 'true'
   or o.receipt->'courier_collection'->>'courier_id' is distinct from d.courier_id::text
   or not exists(select 1 from public.couriers c where c.id=d.courier_id and c.fleet_type='propria'
       and (c.store_id=p_store or public.pitacco_courier_test_access(c.id,p_store)))
   or exists(select 1 from public.pitacco_delivery_pay_snapshots p where p.delivery_id=d.id)
  then return 'review';end if;
 end if;
 insert into pitacco_private.food99_legacy_completion_proofs(order_id,store_id,request_id,provider_order_id,delivery_id,courier_id,prior_status,official_status,observed_at)
 values(o.id,o.store_id,o.request_id,p_external,d.id,d.courier_id,p_expected,p_official,p_observed);
 update public.orders set preparation_status='completed',receipt=receipt||jsonb_build_object('provider_status',600,'provider_external_completion_observed_at',p_observed,'provider_completion_evidence','legacy_sandbox_official_read') where id=o.id;
 if d.id is not null then
  update public.deliveries set status='entregue',updated_at=clock_timestamp() where id=d.id;
  if not exists(select 1 from public.deliveries where id=d.id and status='entregue' and delivery_code_verified_at is null and courier_payment=0)
  or exists(select 1 from public.pitacco_delivery_pay_snapshots where delivery_id=d.id)
  then raise exception '99FOOD_LEGACY_FINANCIAL_OR_PROOF_SIDE_EFFECT';end if;
 end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(o.store_id,o.id,'99food_legacy_sandbox_external_completion',jsonb_build_object('official_status',600,'official_read_at',p_observed,'local_pin_verified',false,'delivery',d.id,'prior_status',p_expected));
 return 'reconciled';
end $reconcile$;
revoke all on function pitacco_private.food99_reconcile_legacy_completion(uuid,uuid,uuid,text,integer,integer,timestamptz) from public,anon,authenticated,service_role;
do $guard$ begin
 if exists(select 1 from pg_roles where rolname='pitacco_99food_courier') then
 execute 'revoke all on pitacco_private.food99_legacy_completion_proofs from pitacco_99food_courier';
 execute 'revoke all on function pitacco_private.food99_reconcile_legacy_completion(uuid,uuid,uuid,text,integer,integer,timestamptz) from pitacco_99food_courier';
 end if;
end $guard$;
commit;
