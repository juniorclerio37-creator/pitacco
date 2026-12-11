-- Staged own-delivery completion contract for 99Food sandbox only.
-- No PIN is stored. Existing marketplace and own-menu rules remain unchanged.
begin;
create table if not exists pitacco_private.food99_delivery_reservations(
 journal_id uuid primary key references pitacco_private.food99_action_journal(id),
 delivery_id uuid not null references public.deliveries(id), courier_id uuid not null references public.couriers(id)
);
alter table pitacco_private.food99_delivery_reservations enable row level security;
revoke all on pitacco_private.food99_delivery_reservations from public,anon,authenticated,service_role;
create table if not exists pitacco_private.food99_delivery_proofs(
 journal_id uuid primary key references pitacco_private.food99_action_journal(id),
 delivery_id uuid not null unique references public.deliveries(id),
 store_id uuid not null, order_id uuid not null, courier_id uuid not null, actor_id uuid not null,
 confirmed_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.food99_delivery_proofs enable row level security;
revoke all on pitacco_private.food99_delivery_proofs from public,anon,authenticated,service_role;

-- A trusted server must validate the live courier session and pilot enrollment
-- before calling this private function. Never take actor_id from a client body.
create or replace function pitacco_private.food99_reserve_delivery_code(
 p_store uuid,p_order uuid,p_request uuid,p_external text,p_actor uuid,p_delivery uuid,p_expected integer
) returns uuid language plpgsql security invoker set search_path='' as $$
declare d public.deliveries%rowtype; o public.orders%rowtype; c public.couriers%rowtype; p jsonb; j uuid;
begin
 select * into d from public.deliveries where id=p_delivery and store_id=p_store and order_id=p_order for update;
 if not found or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status is distinct from 'retirada' or d.collected_at is null or d.arrived_at is null or d.courier_id is null
 or d.delivery_code_verified_at is not null then raise exception '99FOOD_DELIVERY_NOT_READY';end if;
 select * into c from public.couriers where id=d.courier_id and store_id=p_store and user_id=p_actor and active;
 if not found then raise exception '99FOOD_COURIER_SCOPE';end if;
 select * into o from public.orders where id=p_order and store_id=p_store for update;
 if not found then raise exception '99FOOD_ORDER_SCOPE';end if;
 p:=pitacco_private.courier_payment_details(o.receipt,o.gross);
 if p->>'state' is distinct from 'paid' or p->>'received_by_courier' is distinct from 'true'
 or o.receipt->'courier_collection'->>'courier_id' is distinct from d.courier_id::text then
 raise exception '99FOOD_PAYMENT_NOT_CONFIRMED';end if;
 j:=pitacco_private.food99_reserve_action(p_store,p_order,p_request,p_external,p_actor,'verify_code',p_expected);
 if j is not null then
  insert into pitacco_private.food99_delivery_reservations(journal_id,delivery_id,courier_id) values(j,d.id,d.courier_id);
 end if;
 return j;
end $$;

-- Fresh official status 600 AND the recorded code acknowledgement are required.
-- Only the assigned, already arrived courier's delivery can be completed.
create or replace function pitacco_private.food99_commit_delivery_code(
 p_journal uuid,p_delivery uuid,p_status integer
) returns boolean language plpgsql security invoker set search_path='' as $$
declare d public.deliveries%rowtype; j pitacco_private.food99_action_journal%rowtype; o public.orders%rowtype; p jsonb; stamp timestamptz;
begin
 if p_status is distinct from 600 then return false;end if;
 select * into j from pitacco_private.food99_action_journal where id=p_journal;
 if not found then return false;end if;
 select * into d from public.deliveries where id=p_delivery and store_id=j.store_id and order_id=j.order_id for update;
 if not found or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status is distinct from 'retirada' or d.collected_at is null or d.arrived_at is null or d.courier_id is null
 or d.delivery_code_verified_at is not null then return false;end if;
 if not exists(select 1 from pitacco_private.food99_delivery_reservations r where r.journal_id=j.id and r.delivery_id=d.id and r.courier_id=d.courier_id) then return false;end if;
 if not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.user_id=j.actor_id and c.active) then return false;end if;
 select * into o from public.orders where id=j.order_id and store_id=j.store_id for update;
 if not found then return false;end if;
 select * into j from pitacco_private.food99_action_journal where id=p_journal for update;
 if j.action is distinct from 'verify_code' or j.state is distinct from 'api_acknowledged'
 or j.acknowledged_at is null or j.provider_errno is distinct from 0 or j.expected_status not in (400,500)
 or o.source is distinct from '99food' or o.request_id is distinct from j.request_id
 or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'ready'
 or o.receipt->'is_test' is distinct from 'true'::jsonb or o.receipt->'test' is distinct from 'true'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb or o.receipt->>'environment' is distinct from 'sandbox'
 or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->>'external_order_id' is distinct from j.provider_order_id
 or o.receipt->'provider_status' is distinct from to_jsonb(j.expected_status) then return false;end if;
 p:=pitacco_private.courier_payment_details(o.receipt,o.gross);
 if p->>'state' is distinct from 'paid' or p->>'received_by_courier' is distinct from 'true'
 or o.receipt->'courier_collection'->>'courier_id' is distinct from d.courier_id::text then return false;end if;
 stamp:=clock_timestamp();
 insert into pitacco_private.food99_delivery_proofs(journal_id,delivery_id,store_id,order_id,courier_id,actor_id,confirmed_at)
 values(j.id,d.id,d.store_id,o.id,d.courier_id,j.actor_id,stamp);
 update pitacco_private.food99_action_journal set state='committed',provider_status=600,committed_at=stamp where id=j.id;
 update public.orders set preparation_status='completed',receipt=receipt||jsonb_build_object('provider_status',600,'provider_code_verified_at',stamp) where id=o.id;
 update public.deliveries set status='entregue',delivery_code_verified_at=stamp,updated_at=stamp where id=d.id;
 insert into public.operation_audit(store_id,order_id,actor,action,details)
 values(d.store_id,o.id,j.actor_id,'99food_sandbox_code_verified',jsonb_build_object('delivery',d.id,'journal_id',j.id,'provider_status',600));
 return true;
end $$;
revoke all on function pitacco_private.food99_reserve_delivery_code(uuid,uuid,uuid,text,uuid,uuid,integer),
 pitacco_private.food99_commit_delivery_code(uuid,uuid,integer) from public,anon,authenticated,service_role;

-- Prevent a direct local PIN timestamp or status update from replacing
-- provider proof. Scope the new guard exclusively to 99Food.
create or replace function pitacco_private.food99_require_delivery_proof()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.source='99food' and new.logistics_provider='loja' and new.status='entregue'
 and not exists(select 1 from pitacco_private.food99_delivery_proofs p
 join pitacco_private.food99_action_journal j on j.id=p.journal_id and j.state='committed' and j.provider_status=600
 where p.delivery_id=new.id and p.store_id=new.store_id and p.order_id=new.order_id
 and p.courier_id=new.courier_id and p.confirmed_at=new.delivery_code_verified_at)
 then raise exception '99Food exige confirmação oficial da entrega' using errcode='23514';end if;
 return new;
end $$;
revoke all on function pitacco_private.food99_require_delivery_proof() from public,anon,authenticated,service_role;
drop trigger if exists food99_require_delivery_proof on public.deliveries;
create trigger food99_require_delivery_proof before insert or update of status,delivery_code_verified_at on public.deliveries
 for each row execute function pitacco_private.food99_require_delivery_proof();
commit;
