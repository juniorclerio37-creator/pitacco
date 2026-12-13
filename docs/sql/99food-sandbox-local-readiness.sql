-- Staged local readiness for newly admitted self-delivery sandbox orders.
-- Do not enable departure_pilots until Food confirms handling of Order Ready
-- and the shared dispatch/cancellation reservations and worker are installed.
-- Requires a durable official Ready ACK and fresh detail still at 200.
begin;
create table if not exists pitacco_private.food99_local_ready_proofs(
 order_id uuid primary key references public.orders(id),
 store_id uuid not null references public.stores(id),
 request_id uuid not null unique references pitacco_private.food99_preparation_requests(id),
 actor_id uuid not null,
 provider_order_id text not null check(provider_order_id ~ '^[1-9][0-9]{0,18}$'),
 observed_at timestamptz not null,
 journal_id uuid not null unique references pitacco_private.food99_action_journal(id),
 ready_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.food99_local_ready_proofs enable row level security;
revoke all on pitacco_private.food99_local_ready_proofs from public,anon,authenticated,service_role;

-- Private worker supplies a freshly authenticated, exact-order detail (200).
-- It must never be called directly by the browser, or substitute a GET for the official Ready ACK.
create or replace function pitacco_private.food99_commit_local_ready(
 p_request uuid,p_external text,p_status integer,p_observed timestamptz
) returns boolean language plpgsql security invoker set search_path='' as $ready$
declare q pitacco_private.food99_preparation_requests%rowtype; o public.orders%rowtype; d public.deliveries%rowtype; dest text; v_journal uuid;
begin
 if p_status is distinct from 200 or p_observed is null
 or p_observed<clock_timestamp()-interval '30 seconds'
 or p_observed>clock_timestamp()+interval '5 seconds' then return false;end if;
 select * into q from pitacco_private.food99_preparation_requests where id=p_request;
 if not found then return false;end if;
 select * into o from public.orders where id=q.order_id and store_id=q.store_id for update;
 if not found then return false;end if;
 select * into q from pitacco_private.food99_preparation_requests where id=p_request for update;
 if q.action is distinct from 'ready' or q.state is distinct from 'claimed' or q.actor_id is null
 or q.order_id is distinct from o.id or q.store_id is distinct from o.store_id
 or o.source is distinct from '99food' or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'preparing'
 or o.receipt->'provider_status' is distinct from '200'::jsonb or o.request_id is null
 or o.receipt->>'external_order_id' is distinct from p_external
 or coalesce(p_external,'') !~ '^[1-9][0-9]{0,18}$'
 or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb
 or o.receipt->'is_test' is distinct from 'true'::jsonb or o.receipt->'test' is distinct from 'true'::jsonb
 or o.receipt->>'environment' is distinct from 'sandbox' or o.receipt->>'logistics' is distinct from 'loja'
 or not exists(select 1 from pitacco_private.food99_departure_pilots p where p.store_id=o.store_id and p.enabled and o.created_at>=p.cutover_at)
 or not exists(select 1 from pitacco_private.food99_preparation_pilots p where p.store_id=o.store_id and p.enabled)
 or not exists(select 1 from pitacco_private.food99_dispatch_pilots p where p.store_id=o.store_id and p.enabled and o.created_at>=p.cutover_at)
 or not exists(select 1 from public.store_members m join auth.users u on u.id=m.user_id where m.store_id=o.store_id and m.user_id=q.actor_id and m.role='gestor' and (u.banned_until is null or u.banned_until<=now()))
 or pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(o.store_id)->>'plan_access' is distinct from 'ready'
 or not exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=o.id and j.store_id=o.store_id and j.request_id=o.request_id and j.provider_order_id=p_external and j.action='confirm' and j.state='committed' and j.provider_status=200)
 or exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=o.id and j.action<>'ready' and j.state not in ('committed','invalid_code'))
 or exists(select 1 from pitacco_private.food99_preparation_requests x where x.order_id=o.id and x.id<>q.id and x.state in ('queued','claimed','review'))
 or exists(select 1 from public.deliveries where order_id=o.id)
 then return false;end if;
 select j.id into v_journal from pitacco_private.food99_action_journal j
 where j.order_id=o.id and j.store_id=o.store_id and j.request_id=o.request_id and j.provider_order_id=p_external
 and j.actor_id=q.actor_id and j.action='ready' and j.expected_status=200
 and j.state='api_acknowledged' and j.provider_errno=0 and j.acknowledged_at is not null for update;
 if not found then return false;end if;
 dest:=nullif(btrim(o.receipt->>'address'),'');
 if dest is null or length(dest)>500 then return false;end if;
 insert into pitacco_private.food99_local_ready_proofs(order_id,store_id,request_id,actor_id,provider_order_id,observed_at,journal_id)
 values(o.id,o.store_id,q.id,q.actor_id,p_external,p_observed,v_journal);
 update public.orders set preparation_status='ready',
 receipt=receipt||jsonb_build_object('provider_ready_pending',false,'provider_ready_at_status_200',true,'provider_ready_confirmed_at',clock_timestamp(),'local_ready_confirmed_at',clock_timestamp())
 where id=o.id;
 -- Do not invent ETA or coordinates; official detail or authorized assignment
 -- may populate them later. Automatic assignment retains existing guards.
 select * into d from public.deliveries where order_id=o.id limit 1;
 if found then
  if d.store_id is distinct from o.store_id or d.source is distinct from '99food'
   or d.logistics_provider is distinct from 'loja' or d.status is distinct from 'pendente'
   or d.courier_id is not null or d.collected_at is not null or d.requires_delivery_code is distinct from true
  then raise exception '99FOOD_LOCAL_READY_DELIVERY_CONFLICT';end if;
 else
  insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status,requires_delivery_code)
  values(o.store_id,o.id,coalesce(nullif(btrim(o.receipt->>'customer'),''),'Cliente'),dest,'99food','loja','pendente',true);
 end if;
 update pitacco_private.food99_action_journal set state='committed',provider_status=200,committed_at=clock_timestamp() where id=v_journal;
 update pitacco_private.food99_preparation_requests set state='confirmed',resolved_at=clock_timestamp() where id=q.id and state='claimed';
 if not found then raise exception '99FOOD_LOCAL_READY_REQUEST_CHANGED';end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(o.store_id,o.id,q.actor_id,'99food_local_ready',jsonb_build_object('request_id',q.id,'provider_status',200,'provider_ready_pending',false,'journal_id',v_journal));
 return true;
end $ready$;
revoke all on function pitacco_private.food99_commit_local_ready(uuid,text,integer,timestamptz) from public,anon,authenticated,service_role;
-- No changes to existing assignment/cancel functions in this migration.
-- Those must be upgraded together with dispatch reservation before activation.
commit;
