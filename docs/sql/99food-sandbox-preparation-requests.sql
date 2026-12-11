-- Staged merchant request bridge. Disabled until a dedicated worker and
-- sandbox store are explicitly enrolled. No credentials, codes or provider
-- actions are exposed to the browser. Never grant direct access to the queue.
begin;
create table if not exists pitacco_private.food99_preparation_pilots(
 store_id uuid primary key references public.stores(id), enabled boolean not null default false
);
create table if not exists pitacco_private.food99_preparation_requests(
 id uuid primary key default gen_random_uuid(), order_id uuid not null references public.orders(id),
 store_id uuid not null references public.stores(id), actor_id uuid not null,
 action text not null check(action in ('confirm','ready')),
 state text not null default 'queued' check(state in ('queued','claimed','confirmed','review')),
 created_at timestamptz not null default clock_timestamp(),
 claimed_at timestamptz, resolved_at timestamptz,
 unique(order_id,action)
);
alter table pitacco_private.food99_preparation_pilots enable row level security;
alter table pitacco_private.food99_preparation_requests enable row level security;
revoke all on pitacco_private.food99_preparation_pilots,pitacco_private.food99_preparation_requests from public,anon,authenticated,service_role;

-- Authenticated manager can only enqueue intent, never supply provider IDs,
-- mark provider acknowledgement or mutate the order directly.
create or replace function public.pitacco_99food_request_preparation(p_order uuid,p_action text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare o public.orders%rowtype; a uuid:=auth.uid(); req pitacco_private.food99_preparation_requests%rowtype;
begin
 if a is null or p_action is null or p_action not in ('confirm','ready') then raise exception 'Ação inválida' using errcode='42501';end if;
 select * into o from public.orders where id=p_order for update;
 if not found or not public.is_store_manager(o.store_id) then raise exception 'Pedido indisponível' using errcode='42501';end if;
 if o.source is distinct from '99food' or o.receipt->'is_test' is distinct from 'true'::jsonb
 or o.receipt->'test' is distinct from 'true'::jsonb or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb
 or o.receipt->>'environment' is distinct from 'sandbox' or o.receipt->>'logistics' is distinct from 'loja'
 or o.request_id is null or coalesce(o.receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or not exists(select 1 from pitacco_private.food99_preparation_pilots where store_id=o.store_id and enabled)
 then raise exception 'Ações 99Food ainda não liberadas para este pedido' using errcode='42501';end if;
 if pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(o.store_id)->>'plan_access' is distinct from 'ready' then
 raise exception 'Loja indisponível para operar pedidos';end if;
 select * into req from pitacco_private.food99_preparation_requests where order_id=o.id and action=p_action;
 if found then return jsonb_build_object('status',req.state);end if;
 if not coalesce(((p_action='confirm' and o.status='pending' and o.receipt->'provider_status'='100'::jsonb)
 or (p_action='ready' and o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb)),false)
 then raise exception 'Pedido não está na etapa esperada';end if;
 insert into pitacco_private.food99_preparation_requests(order_id,store_id,actor_id,action)
 values(o.id,o.store_id,a,p_action) returning * into req;
 return jsonb_build_object('status',req.state);
end $$;
revoke all on function public.pitacco_99food_request_preparation(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99food_request_preparation(uuid,text) to authenticated;

-- Private worker claims at most one request. Never reclaim automatically:
-- a crash between provider call and journal commit requires reconciliation.
create or replace function pitacco_private.food99_claim_preparation(p_store uuid)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare req pitacco_private.food99_preparation_requests%rowtype;
begin
 if not exists(select 1 from pitacco_private.food99_preparation_pilots where store_id=p_store and enabled) then return null;end if;
 select * into req from pitacco_private.food99_preparation_requests where store_id=p_store and state='queued'
 order by created_at,id limit 1 for update skip locked;
 if not found then return null;end if;
 update pitacco_private.food99_preparation_requests set state='claimed',claimed_at=clock_timestamp() where id=req.id;
 return jsonb_build_object('id',req.id,'order_id',req.order_id,'store_id',req.store_id,'actor_id',req.actor_id,'action',req.action);
end $$;
create or replace function pitacco_private.food99_finish_preparation(p_id uuid,p_status text)
returns boolean language plpgsql security invoker set search_path='' as $$
begin
 if p_status is null or p_status not in ('confirmed','review') then raise exception 'invalid_request_result';end if;
 update pitacco_private.food99_preparation_requests r set state=p_status,resolved_at=clock_timestamp()
 where r.id=p_id and r.state='claimed' and (p_status='review' or exists(
 select 1 from pitacco_private.food99_action_journal j where j.order_id=r.order_id and j.store_id=r.store_id and j.action=r.action and j.actor_id=r.actor_id and j.state='committed'));
 return found;
end $$;
revoke all on function pitacco_private.food99_claim_preparation(uuid),pitacco_private.food99_finish_preparation(uuid,text) from public,anon,authenticated,service_role;
notify pgrst,'reload schema';
commit;
