-- All merchants: auditable exception for their own couriers when a customer
-- cannot present a PIN. Marketplace deliveries are never eligible.
-- Does not assert that the PIN was verified and does not touch payment records.
alter table public.deliveries
  add column if not exists completion_without_code_at timestamptz;

comment on column public.deliveries.completion_without_code_at is
  'Set only after an authenticated own-store courier confirms delivered without customer PIN; NULL for ordinary PIN verification.';

-- Evidence is recorded before setting the delivery to 'entregue'.
-- The exception is considered proof ONLY if tied to the same order, courier,
-- store, actor and exact timestamp; a forged delivery column is not enough.
create table if not exists pitacco_private.direct_delivery_confirmations (
 delivery_id uuid primary key references public.deliveries(id) on delete cascade,
 store_id uuid not null references public.stores(id) on delete cascade,
 order_id uuid not null references public.orders(id) on delete cascade,
 courier_id uuid not null references public.couriers(id),
 actor uuid not null,
 confirmed_at timestamptz not null default now()
);
alter table pitacco_private.direct_delivery_confirmations enable row level security;
revoke all on pitacco_private.direct_delivery_confirmations from public,anon,authenticated;

-- Preserve the existing PIN guard for every normal and marketplace delivery.
-- Replace only the inner proof condition, after checking its precise signature.
-- This works with both the canonical PostgreSQL test migrations and live guard.
do $migration$
declare
  current_definition text;
  old_clause constant text := 'if new.arrived_at is null or new.delivery_code_verified_at is null then';
  replacement text;
begin
  select pg_catalog.pg_get_functiondef(
    'pitacco_private.require_courier_arrival_and_proof()'::pg_catalog.regprocedure
  ) into current_definition;
  if current_definition is null or pg_catalog.strpos(current_definition,old_clause)=0 then
    raise exception 'Proof guard changed: inspect before deploying the no-code feature';
  end if;
  replacement:=$new$
    if new.arrived_at is null or (
      new.delivery_code_verified_at is null and not (
       new.source='proprio' and new.logistics_provider='loja'
       and new.completion_without_code_at is not null
       and exists (
        select 1 from pitacco_private.direct_delivery_confirmations proof
        where proof.delivery_id=new.id and proof.store_id=new.store_id
          and proof.order_id=new.order_id and proof.courier_id=new.courier_id
          and proof.actor=(select auth.uid())
          and proof.confirmed_at=new.completion_without_code_at
       )
      )
    ) then$new$;
  execute pg_catalog.replace(current_definition,old_clause,replacement);
end $migration$;

create or replace function public.pitacco_driver_complete_without_code(p_delivery uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $body$
declare
  delivery public.deliveries%rowtype;
  purchase public.orders%rowtype;
  actor_id uuid := (select auth.uid());
  stamped timestamptz := pg_catalog.now();
begin
  if actor_id is null or not public.pitacco_courier_session_ready() then
    raise exception 'Sessão do entregador não autorizada' using errcode='42501';
  end if;

  select src.* into delivery
  from public.deliveries src
  join public.couriers courier
    on courier.id=src.courier_id and courier.active
    and courier.user_id=actor_id
    and (
      courier.store_id=src.store_id
      or public.pitacco_courier_test_access(courier.id,src.store_id)
    )
  where src.id=p_delivery and src.source='proprio'
    and src.logistics_provider='loja'
  for update of src;

  if not found then
    raise exception 'Entrega própria não autorizada' using errcode='42501';
  end if;

  select * into purchase from public.orders
  where id=delivery.order_id and store_id=delivery.store_id
  for share;
  if not found or purchase.source<>'proprio' then
    raise exception 'Esta entrega exige confirmação oficial da plataforma' using errcode='42501';
  end if;

  if delivery.status='entregue' then
    if delivery.completion_without_code_at is not null
       and exists (
         select 1 from pitacco_private.direct_delivery_confirmations proof
         where proof.delivery_id=delivery.id and proof.store_id=delivery.store_id
           and proof.courier_id=delivery.courier_id and proof.actor=actor_id
       ) then
      return pg_catalog.jsonb_build_object('delivered',true,'confirmation_mode','without_code');
    end if;
    raise exception 'Entrega já finalizada por outro método' using errcode='23514';
  end if;

  if delivery.status<>'retirada' or delivery.arrived_at is null then
    raise exception 'Registre primeiro a coleta e a chegada ao cliente' using errcode='42501';
  end if;

  -- Do not change payment status or acknowledge money the courier never received.
  if pitacco_private.courier_payment_details(purchase.receipt,purchase.gross)->>'state'='collect' then
    raise exception 'Confirme o recebimento da cobrança antes de finalizar' using errcode='23514';
  end if;

  insert into pitacco_private.direct_delivery_confirmations
    (delivery_id,store_id,order_id,courier_id,actor,confirmed_at)
  values
    (delivery.id,delivery.store_id,delivery.order_id,delivery.courier_id,actor_id,stamped);

  update public.deliveries
  set status='entregue', completion_without_code_at=stamped, updated_at=stamped
  where id=delivery.id and status='retirada';

  if not found then
    raise exception 'Entrega mudou de situação; atualize o aplicativo' using errcode='23514';
  end if;

  insert into public.operation_audit (store_id,order_id,actor,action,details)
  values (
    delivery.store_id,delivery.order_id,actor_id,'courier_delivery_completed_without_code',
    pg_catalog.jsonb_build_object(
      'delivery_id',delivery.id,'courier_id',delivery.courier_id,
      'mode','without_code','completed_at',stamped,'pin_verified',false
    )
  );

  return pg_catalog.jsonb_build_object(
    'delivered',true,'confirmation_mode','without_code'
  );
end
$body$;

revoke all on function public.pitacco_driver_complete_without_code(uuid)
  from public,anon,authenticated;
grant execute on function public.pitacco_driver_complete_without_code(uuid)
  to authenticated,service_role;
