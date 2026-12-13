-- Production preparation intent queue. No activation, provider calls or
-- mutations of existing sandbox tables. Only admitted orders may be queued.
begin;
alter table pitacco_private.food99_production_pilot add column if not exists actions_enabled boolean not null default false;
create table if not exists pitacco_private.food99_production_actions(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id),
 order_id uuid not null references public.orders(id),
 action text not null check(action in ('confirm','ready','cancel')),
 actor_id uuid,
 reason_id integer,
 reason text,
 state text not null default 'queued' check(state in ('queued','reserved','acknowledged','review','uncertain','committed')),
 provider_errno integer,
 provider_status integer,
 created_at timestamptz not null default clock_timestamp(),
 reserved_at timestamptz,
 acknowledged_at timestamptz,
 committed_at timestamptz,
 check(actor_id is not null or action='confirm'),
 check((action='cancel' and reason_id in (1010,1020,1030,1040,1050,1060,1070,1071,1072,1073,1074,1080)
 and reason_id is not null and (reason_id<>1080 or nullif(btrim(reason),'') is not null))
 or (action<>'cancel' and reason_id is null and reason is null)),
 check(reason is null or length(reason)<=200),
 unique(order_id,action)
);
alter table pitacco_private.food99_production_actions enable row level security;
revoke all on pitacco_private.food99_production_actions from public,anon,authenticated,service_role;

create or replace function pitacco_private.food99_production_auto_policy(p_store uuid)
returns boolean language sql stable security invoker set search_path='' as $policy$
 select exists(select 1 from public.acceptance_settings a where a.store_id=p_store
 and a.source='99food' and a.enabled and a.mode='automatic')
 and exists(select 1 from pitacco_private.food99_production_pilot p where p.store_id=p_store and p.enabled and p.actions_enabled)
$policy$;
revoke all on function pitacco_private.food99_production_auto_policy(uuid) from public,anon,authenticated,service_role;

-- Internal enqueue helper. Only an authenticated merchant RPC or trusted
-- worker can invoke it; NULL actor represents the existing automatic policy.
create or replace function pitacco_private.food99_production_enqueue(
 p_order uuid,p_actor uuid,p_action text,p_reason_id integer default null,p_reason text default null
) returns jsonb language plpgsql security invoker set search_path='' as $enqueue$
declare o public.orders%rowtype; q pitacco_private.food99_production_actions%rowtype;
begin
 if p_action is null or p_action not in ('confirm','ready','cancel') then raise exception '99FOOD_ACTION_INVALID';end if;
 select * into o from public.orders where id=p_order for update;
 if not found or o.store_id is distinct from '8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
 or o.source is distinct from '99food'
 or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->'is_test' is distinct from 'false'::jsonb
 or o.receipt->'test' is distinct from 'false'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or not exists(select 1 from pitacco_private.food99_production_admissions a
 where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 and a.provider_order_id=o.receipt->>'external_order_id')
 or not exists(select 1 from pitacco_private.food99_production_pilot p
 where p.store_id=o.store_id and p.enabled and p.actions_enabled and o.created_at>=p.cutover_at)
 then raise exception '99FOOD_PRODUCTION_ACTION_DISABLED' using errcode='42501';end if;
 if p_actor is null and (p_action<>'confirm' or not pitacco_private.food99_production_auto_policy(o.store_id)
 or o.created_at<clock_timestamp()-interval '120 seconds' or o.scheduled_for is not null)
 then raise exception '99FOOD_AUTO_NOT_ALLOWED' using errcode='42501';end if;
 if pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(o.store_id)->>'plan_access' is distinct from 'ready'
 then raise exception '99FOOD_COMMERCIAL_GATE';end if;
 if p_action='cancel' then
  if p_actor is null or p_reason_id is null or p_reason_id not in (1010,1020,1030,1040,1050,1060,1070,1071,1072,1073,1074,1080)
  or (p_reason_id in (1060,1071,1072) and o.receipt->>'logistics' is distinct from 'loja')
  or (p_reason_id=1080 and nullif(btrim(p_reason),'') is null)
  or length(p_reason)>200 then raise exception '99FOOD_INVALID_REASON';end if;
 elsif p_reason_id is not null or p_reason is not null then raise exception '99FOOD_INVALID_REASON';end if;
 select * into q from pitacco_private.food99_production_actions where order_id=o.id and action=p_action;
 if found then
  if q.reason_id is distinct from p_reason_id or q.reason is distinct from p_reason then
   raise exception '99FOOD_ACTION_CONFLICT';end if;
  if p_actor is not null and q.actor_id is null and q.state='queued'
  and not pitacco_private.food99_production_auto_policy(o.store_id) then
   update pitacco_private.food99_production_actions set actor_id=p_actor where id=q.id and state='queued' returning * into q;
  end if;
  return jsonb_build_object('status',q.state);
 end if;
 if not coalesce((
 (p_action='confirm' and o.status='pending' and o.preparation_status='preparing' and o.receipt->'provider_status'='100'::jsonb)
 or (p_action='ready' and o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb)
 or (p_action='cancel' and o.status in ('pending','accepted') and o.receipt->'provider_status' in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb))
 ),false) then raise exception '99FOOD_ACTION_STATE';end if;
 if exists(select 1 from pitacco_private.food99_production_actions a where a.order_id=o.id and a.state<>'committed')
 then raise exception '99FOOD_ACTION_PENDING';end if;
 insert into pitacco_private.food99_production_actions(store_id,order_id,action,actor_id,reason_id,reason)
 values(o.store_id,o.id,p_action,p_actor,p_reason_id,p_reason) returning * into q;
 return jsonb_build_object('status',q.state);
end $enqueue$;
revoke all on function pitacco_private.food99_production_enqueue(uuid,uuid,text,integer,text) from public,anon,authenticated,service_role;

-- Merchant RPC accepts intent, never provider IDs or confirmation evidence.
create or replace function public.pitacco_99food_production_request(
 p_order uuid,p_action text,p_reason_id integer default null,p_reason text default null
) returns jsonb language plpgsql security definer set search_path='' as $request$
declare a uuid:=auth.uid(); s uuid;
begin
 select store_id into s from public.orders where id=p_order;
 if a is null or s is null or not public.is_store_manager(s) then
  raise exception 'Pedido indisponível' using errcode='42501';end if;
 return pitacco_private.food99_production_enqueue(p_order,a,p_action,p_reason_id,p_reason);
end $request$;
revoke all on function public.pitacco_99food_production_request(uuid,text,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99food_production_request(uuid,text,integer,text) to authenticated;

-- Reserve exact queue row durably. An ambiguous or interrupted send is never
-- requeued; only a separate read-only reconciliation may resolve it.
create or replace function pitacco_private.food99_production_reserve(p_id uuid)
returns boolean language plpgsql security invoker set search_path='' as $reserve$
declare q pitacco_private.food99_production_actions%rowtype; o public.orders%rowtype;
begin
 select * into q from pitacco_private.food99_production_actions where id=p_id;
 if not found then return false;end if;
 select * into o from public.orders where id=q.order_id and store_id=q.store_id for update;
 if not found then return false;end if;
 select * into q from pitacco_private.food99_production_actions where id=p_id for update;
 if q.state<>'queued'
 or not exists(select 1 from pitacco_private.food99_production_pilot p where p.store_id=q.store_id and p.enabled and p.actions_enabled and o.created_at>=p.cutover_at)
 or (q.actor_id is null and (not pitacco_private.food99_production_auto_policy(q.store_id)
 or q.created_at<clock_timestamp()-interval '120 seconds'))
 or (q.actor_id is not null and not exists(select 1 from public.store_members m
 where m.store_id=q.store_id and m.user_id=q.actor_id and m.role='gestor'))
 or pitacco_private.control_store_order_gate(q.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(q.store_id)->>'plan_access' is distinct from 'ready'
 or not coalesce(((q.action='confirm' and o.status='pending' and o.receipt->'provider_status'='100'::jsonb)
 or (q.action='ready' and o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb)
 or (q.action='cancel' and o.status in ('pending','accepted') and o.receipt->'provider_status' in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb))),false)
 then return false;end if;
 update pitacco_private.food99_production_actions set state='reserved',reserved_at=clock_timestamp() where id=q.id;
 return true;
end $reserve$;
create or replace function pitacco_private.food99_production_record(p_id uuid,p_state text,p_errno integer)
returns boolean language plpgsql security invoker set search_path='' as $record$
begin
 if p_state is null or p_state not in ('acknowledged','uncertain','review')
 or (p_state='acknowledged' and p_errno is distinct from 0) then raise exception '99FOOD_JOURNAL_STATE';end if;
 update pitacco_private.food99_production_actions set state=p_state,provider_errno=p_errno,
 acknowledged_at=case when p_state='acknowledged' then clock_timestamp() else null end
 where id=p_id and state='reserved';
 return found;
end $record$;
revoke all on function pitacco_private.food99_production_reserve(uuid),pitacco_private.food99_production_record(uuid,text,integer) from public,anon,authenticated,service_role;
-- Commit only after an acknowledged action AND a fresh scoped provider read.
-- Cancellation and delivery effects are kept for a dedicated custody/refund
-- reconciliation path; never close a courier route or issue a refund here.
create or replace function pitacco_private.food99_production_commit_preparation(p_id uuid,p_status integer)
returns boolean language plpgsql security invoker set search_path='' as $commit$
declare q pitacco_private.food99_production_actions%rowtype; o public.orders%rowtype;
begin
 select * into q from pitacco_private.food99_production_actions where id=p_id;
 if not found then return false;end if;
 select * into o from public.orders where id=q.order_id and store_id=q.store_id for update;
 if not found then return false;end if;
 select * into q from pitacco_private.food99_production_actions where id=p_id for update;
 if q.state='committed' then return q.provider_status is not distinct from p_status;end if;
 if q.state<>'acknowledged' or q.provider_errno is distinct from 0 or q.acknowledged_at is null
 or o.source is distinct from '99food' or o.receipt->>'environment' is distinct from 'production'
 or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
 or o.receipt->'is_test' is distinct from 'false'::jsonb or o.receipt->'test' is distinct from 'false'::jsonb
 or not exists(select 1 from pitacco_private.food99_production_admissions a
 where a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id and a.provider_order_id=o.receipt->>'external_order_id')
 then return false;end if;
 if q.action='confirm' and p_status=200 and o.status='pending' and o.preparation_status='preparing'
 and o.receipt->'provider_status'='100'::jsonb then
  update public.orders set status='accepted',accepted_at=clock_timestamp(),
   receipt=receipt||jsonb_build_object('provider_status',200,'provider_accept_confirmed_at',clock_timestamp())
  where id=o.id;
 elsif q.action='ready' and p_status in (200,400,500) and o.status='accepted'
 and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb then
  update public.orders set preparation_status='ready',
   receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_ready_confirmed_at',clock_timestamp())
  where id=o.id;
 else return false;end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(o.store_id,o.id,q.actor_id,'99food_production_'||q.action,
 jsonb_build_object('journal_id',q.id,'provider_status',p_status,'request_origin',case when q.actor_id is null then 'automatic' else 'manual' end));
 update pitacco_private.food99_production_actions set state='committed',provider_status=p_status,committed_at=clock_timestamp() where id=q.id;
 return true;
end $commit$;
revoke all on function pitacco_private.food99_production_commit_preparation(uuid,integer) from public,anon,authenticated,service_role;

-- Capabilities are returned only for admitted orders of the authenticated
-- manager's store. Preparation is not advertised until the operator confirms
-- the production worker and callback are operational. Default is OFF.
alter table pitacco_private.food99_production_pilot
 add column if not exists actions_enabled boolean not null default false;
create or replace function public.pitacco_99food_production_capabilities(p_store uuid,p_orders uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $caps$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then
  raise exception 'Loja indisponível' using errcode='42501';end if;
 if coalesce(cardinality(p_orders),0)>100 then raise exception '99FOOD_BATCH_LIMIT';end if;
 return coalesce((select jsonb_agg(a.order_id) from pitacco_private.food99_production_admissions a
 join pitacco_private.food99_production_pilot p on p.store_id=a.store_id and p.enabled and p.actions_enabled
 join public.orders o on o.id=a.order_id and o.store_id=a.store_id and o.request_id=a.request_id
 where a.store_id=p_store and a.order_id=any(p_orders) and o.source='99food'
 and o.status in ('pending','accepted') and o.receipt->>'environment'='production'
 and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->'is_test'='false'::jsonb
 and o.receipt->'test'='false'::jsonb),'[]'::jsonb);
end $caps$;
revoke all on function public.pitacco_99food_production_capabilities(uuid,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99food_production_capabilities(uuid,uuid[]) to authenticated;

-- Trusted worker: automatic queue is bounded to a recent admitted new order.
-- No automatic acceptance of old imports or scheduled orders.
create or replace function pitacco_private.food99_production_enqueue_auto()
returns jsonb language plpgsql security invoker set search_path='' as $auto$
declare o uuid; s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
begin
 if not pitacco_private.food99_production_auto_policy(s)
 or pitacco_private.control_store_order_gate(s)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(s)->>'plan_access' is distinct from 'ready'
 then return null;end if;
 select p.id into o from public.orders p
 join pitacco_private.food99_production_admissions a on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 join pitacco_private.food99_production_pilot g on g.store_id=p.store_id and g.enabled and g.actions_enabled
 where p.store_id=s and p.source='99food' and p.status='pending'
 and p.preparation_status='preparing' and p.receipt->'provider_status'='100'::jsonb
 and p.created_at>=g.cutover_at and p.created_at>=clock_timestamp()-interval '120 seconds'
 and a.created_at>=clock_timestamp()-interval '120 seconds' and p.scheduled_for is null
 and not exists(select 1 from pitacco_private.food99_production_actions q where q.order_id=p.id)
 order by p.created_at,p.id limit 1 for update of p skip locked;
 if not found then return null;end if;
 return pitacco_private.food99_production_enqueue(o,null,'confirm');
end $auto$;

-- Read-only authorization check performed immediately before POST, including
-- a second check after the durable reservation. It returns no personal data.
create or replace function pitacco_private.food99_production_can_send(p_id uuid,p_reserved boolean)
returns boolean language sql stable security invoker set search_path='' as $send$
 select exists(
 select 1 from pitacco_private.food99_production_actions q
 join public.orders o on o.id=q.order_id and o.store_id=q.store_id
 join pitacco_private.food99_production_admissions a on a.order_id=o.id and a.store_id=o.store_id and a.request_id=o.request_id
 join pitacco_private.food99_production_pilot p on p.store_id=o.store_id and p.enabled and p.actions_enabled
 where q.id=p_id and q.state=case when p_reserved then 'reserved' else 'queued' end
 and q.action in ('confirm','ready','cancel')
 and o.created_at>=p.cutover_at and o.source='99food'
 and o.receipt->>'environment'='production'
 and o.receipt->'provider_sandbox'='false'::jsonb and o.receipt->'is_test'='false'::jsonb and o.receipt->'test'='false'::jsonb
 and a.provider_order_id=o.receipt->>'external_order_id'
 and ((q.actor_id is null and q.action='confirm' and pitacco_private.food99_production_auto_policy(q.store_id)
 and q.created_at>=clock_timestamp()-interval '120 seconds' and o.created_at>=clock_timestamp()-interval '120 seconds')
 or (q.actor_id is not null and exists(select 1 from public.store_members m
 where m.store_id=q.store_id and m.user_id=q.actor_id and m.role='gestor')))
 and pitacco_private.control_store_order_gate(q.store_id)->>'orders_blocked'='false'
 and pitacco_private.control_store_order_gate(q.store_id)->>'plan_access'='ready'
 and ((q.action='confirm' and o.status='pending' and o.preparation_status='preparing'
 and o.receipt->'provider_status'='100'::jsonb and a.created_at>=clock_timestamp()-interval '250 seconds')
 or (q.action='ready' and o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb)
 or (q.action='cancel' and q.actor_id is not null and o.status in ('pending','accepted')
 and o.preparation_status<>'completed' and o.receipt->>'logistics'='loja'
 and o.receipt->'provider_status' in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb))))
$send$;
revoke all on function pitacco_private.food99_production_enqueue_auto(),pitacco_private.food99_production_can_send(uuid,boolean) from public,anon,authenticated,service_role;

-- Explicit printing and ready-delivery permissions, independent of admission.
-- No backfill. Android uses the existing accepted-order device fanout.
alter table pitacco_private.food99_production_pilot
 add column if not exists print_enabled boolean not null default false,
 add column if not exists delivery_enabled boolean not null default false;

create or replace function pitacco_private.food99_production_action_effects()
returns trigger language plpgsql security definer set search_path='' as $effects$
declare o public.orders%rowtype; g pitacco_private.food99_production_pilot%rowtype;
 d public.deliveries%rowtype; dest text; lat numeric; lng numeric;
begin
 if new.state<>'committed' or old.state='committed' then return new;end if;
 select * into g from pitacco_private.food99_production_pilot
 where store_id=new.store_id and enabled and actions_enabled;
 if not found then return new;end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 and a.provider_order_id=p.receipt->>'external_order_id'
 where p.id=new.order_id and p.store_id=new.store_id and p.source='99food'
 and p.created_at>=g.cutover_at and p.status='accepted'
 and p.receipt->>'environment'='production'
 and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb
 and p.receipt->'provider_status'=to_jsonb(new.provider_status);
 if not found then return new;end if;
 if new.action='confirm' and g.print_enabled and new.provider_status=200
 and o.preparation_status='preparing' and o.accepted_at>=g.cutover_at
 and o.accepted_at between now()-interval '5 minutes' and now()+interval '1 minute' then
  insert into public.print_jobs(store_id,order_id,sector,printer,width,copy_no,receipt,receipt_text,request_id)
  select o.store_id,o.id,s.sector,s.printer,s.width,n,
   o.receipt||jsonb_build_object('source','99food','number',o.receipt->>'display_number'),
   public.dg_receipt_text(o.receipt||jsonb_build_object('source','99food','number',o.receipt->>'display_number'))
     ||'Setor: '||public.dg_clean_text(s.sector)||' Via: '||n::text||chr(10),
   '00000000-0000-0000-0000-000000000000'::uuid
  from public.print_sectors s cross join lateral generate_series(1,s.copies) n
  where s.store_id=o.store_id and s.enabled and (cardinality(s.sources)=0 or '99food'=any(s.sources))
  and not exists(select 1 from public.print_jobs j where j.order_id=o.id and j.sector=s.sector and j.copy_no=n)
  on conflict do nothing;
 elsif new.action='ready' and g.delivery_enabled and new.provider_status in (200,400,500)
 and o.preparation_status='ready' and o.receipt->>'logistics'='loja' then
  dest:=nullif(btrim(o.receipt->>'address'),'');
  if dest is null or length(dest)>500
   or jsonb_typeof(o.receipt#>'{provider_dispatch,latitude}') is distinct from 'number'
   or jsonb_typeof(o.receipt#>'{provider_dispatch,longitude}') is distinct from 'number'
  then raise exception '99FOOD_PRODUCTION_DESTINATION_REVIEW';end if;
  lat:=(o.receipt#>>'{provider_dispatch,latitude}')::numeric;
  lng:=(o.receipt#>>'{provider_dispatch,longitude}')::numeric;
  if lat not between -34 and 6 or lng not between -74 and -28 then
   raise exception '99FOOD_PRODUCTION_DESTINATION_REVIEW';end if;
  select * into d from public.deliveries where order_id=o.id limit 1;
  if found then
   if d.store_id is distinct from o.store_id or d.source is distinct from '99food'
   or d.logistics_provider is distinct from 'loja' then raise exception '99FOOD_PRODUCTION_DELIVERY_CONFLICT';end if;
  else
   insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status,requires_delivery_code,latitude,longitude)
   values(o.store_id,o.id,coalesce(nullif(btrim(o.receipt->>'customer'),''),'Cliente'),dest,'99food','loja','pendente',true,lat,lng);
  end if;
 end if;
 return new;
end $effects$;
revoke all on function pitacco_private.food99_production_action_effects() from public,anon,authenticated,service_role;
drop trigger if exists food99_production_action_effects on pitacco_private.food99_production_actions;
create trigger food99_production_action_effects after update of state on pitacco_private.food99_production_actions
 for each row execute function pitacco_private.food99_production_action_effects();

-- Verified terminal status from the official detail endpoint, never merely
-- a webhook assertion. No financial refund or provider mutation here.
create or replace function pitacco_private.food99_production_reconcile_cancel(
 p_external text,p_request uuid,p_status integer,p_observed bigint
) returns jsonb language plpgsql security invoker set search_path='' as $cancel$
declare o public.orders%rowtype; s constant uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9'; collected_ids uuid[];
begin
 if p_external is null or p_external!~'^[1-9][0-9]{0,18} or p_request is null or p_status is null or p_status not in (901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or not exists(select 1 from pitacco_private.food99_production_pilot where store_id=s and enabled)
 then return jsonb_build_object('status','review');end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.receipt->>'external_order_id'=p_external
 and p.receipt->>'environment'='production' and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb
 and p.receipt->>'provider_app_id'='5764607618813790295'
 and p.receipt->>'provider_shop_id'='5764608224175853542'
 and p.receipt->>'provider_app_shop_id'=s::text for update of p;
 if not found then return jsonb_build_object('status','not_admitted');end if;
 if o.status='cancelled' and o.receipt->'provider_status'=to_jsonb(p_status)
 and o.receipt ? 'provider_cancel_confirmed_at' then return jsonb_build_object('status','duplicate');end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or o.receipt->>'logistics' is distinct from 'loja'
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and j.state in ('reserved','acknowledged') and j.action<>'cancel'
 and greatest(j.created_at,coalesce(j.acknowledged_at,j.created_at))>clock_timestamp()-interval '2 minutes')
 then return jsonb_build_object('status','review');end if;
 perform 1 from public.deliveries d where d.order_id=o.id order by d.id for update;
 if exists(select 1 from public.deliveries d where d.order_id=o.id and
 (d.store_id is distinct from o.store_id or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status='entregue' or d.delivery_code_verified_at is not null
 or (d.collected_at is not null and not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria'))))
 then return jsonb_build_object('status','review');end if;
 select coalesce(array_agg(d.id),'{}'::uuid[]) into collected_ids from public.deliveries d
 where d.order_id=o.id and d.collected_at is not null;
 update public.orders set status='cancelled',
 receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_cancel_confirmed_at',clock_timestamp(),'provider_refund_review_required',true)
 where id=o.id;
 update public.deliveries set status='cancelada',updated_at=clock_timestamp()
 where order_id=o.id and store_id=s and status not in ('entregue','cancelada');
 if exists(select 1 from unnest(collected_ids) x(id) where not exists(
 select 1 from pitacco_private.own_delivery_returns q where q.delivery_id=x.id and q.order_id=o.id
 and q.store_id=s and q.reason='customer_cancelled' and q.state in ('returning','at_store','received')))
 then raise exception '99FOOD_PRODUCTION_RETURN_NOT_PRESERVED';end if;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and store_id=s and state<>'committed' and action<>'cancel';
 update pitacco_private.food99_production_actions set state='committed',provider_status=p_status,committed_at=clock_timestamp()
 where order_id=o.id and store_id=s and action='cancel' and state='acknowledged' and provider_errno=0;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_cancel_confirmed',jsonb_build_object('provider_status',p_status,'official_observed_epoch',p_observed,'refund_review_required',true));
 return jsonb_build_object('status','cancelled');
end $cancel$;
revoke all on function pitacco_private.food99_production_reconcile_cancel(text,uuid,integer,bigint) from public,anon,authenticated,service_role;

commit;

 or p_request is null or p_status is null or p_status not in (901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 or p_observed is null or p_observed not between extract(epoch from clock_timestamp())-30 and extract(epoch from clock_timestamp())+5
 or not exists(select 1 from pitacco_private.food99_production_pilot where store_id=s and enabled)
 then return jsonb_build_object('status','review');end if;
 select p.* into o from public.orders p join pitacco_private.food99_production_admissions a
 on a.order_id=p.id and a.store_id=p.store_id and a.request_id=p.request_id
 where a.store_id=s and a.provider_order_id=p_external and a.request_id=p_request
 and p.source='99food' and p.receipt->>'external_order_id'=p_external
 and p.receipt->>'environment'='production' and p.receipt->'provider_sandbox'='false'::jsonb
 and p.receipt->'is_test'='false'::jsonb and p.receipt->'test'='false'::jsonb
 and p.receipt->>'provider_app_id'='5764607618813790295'
 and p.receipt->>'provider_shop_id'='5764608224175853542'
 and p.receipt->>'provider_app_shop_id'=s::text for update of p;
 if not found then return jsonb_build_object('status','not_admitted');end if;
 if o.status='cancelled' and o.receipt->'provider_status'=to_jsonb(p_status)
 and o.receipt ? 'provider_cancel_confirmed_at' then return jsonb_build_object('status','duplicate');end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' not in ('100'::jsonb,'200'::jsonb,'400'::jsonb,'500'::jsonb)
 or o.receipt->>'logistics' is distinct from 'loja'
 or exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
 and j.state in ('reserved','acknowledged') and j.action<>'cancel'
 and greatest(j.created_at,coalesce(j.acknowledged_at,j.created_at))>clock_timestamp()-interval '2 minutes')
 then return jsonb_build_object('status','review');end if;
 perform 1 from public.deliveries d where d.order_id=o.id order by d.id for update;
 if exists(select 1 from public.deliveries d where d.order_id=o.id and
 (d.store_id is distinct from o.store_id or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status='entregue' or d.delivery_code_verified_at is not null
 or (d.collected_at is not null and not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria'))))
 then return jsonb_build_object('status','review');end if;
 select coalesce(array_agg(d.id),'{}'::uuid[]) into collected_ids from public.deliveries d
 where d.order_id=o.id and d.collected_at is not null;
 update public.orders set status='cancelled',
 receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_cancel_confirmed_at',clock_timestamp(),'provider_refund_review_required',true)
 where id=o.id;
 update public.deliveries set status='cancelada',updated_at=clock_timestamp()
 where order_id=o.id and store_id=s and status not in ('entregue','cancelada');
 if exists(select 1 from unnest(collected_ids) x(id) where not exists(
 select 1 from pitacco_private.own_delivery_returns q where q.delivery_id=x.id and q.order_id=o.id
 and q.store_id=s and q.reason='customer_cancelled' and q.state in ('returning','at_store','received')))
 then raise exception '99FOOD_PRODUCTION_RETURN_NOT_PRESERVED';end if;
 update pitacco_private.food99_production_actions set state='review',provider_status=p_status
 where order_id=o.id and store_id=s and state<>'committed' and action<>'cancel';
 update pitacco_private.food99_production_actions set state='committed',provider_status=p_status,committed_at=clock_timestamp()
 where order_id=o.id and store_id=s and action='cancel' and state='acknowledged' and provider_errno=0;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_production_cancel_confirmed',jsonb_build_object('provider_status',p_status,'official_observed_epoch',p_observed,'refund_review_required',true));
 return jsonb_build_object('status','cancelled');
end $cancel$;
revoke all on function pitacco_private.food99_production_reconcile_cancel(text,uuid,integer,bigint) from public,anon,authenticated,service_role;

commit;
