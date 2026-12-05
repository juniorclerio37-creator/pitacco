-- All merchants: auditable exception for their own couriers when a customer
-- cannot present a PIN. Marketplace deliveries are never eligible.
-- Does not assert that the PIN was verified and does not touch payment records.
alter table public.deliveries
  add column if not exists completion_without_code_at timestamptz;

comment on column public.deliveries.completion_without_code_at is
  'Set only after an authenticated own-store courier confirms delivered without customer PIN; NULL for ordinary PIN verification.';

-- The existing proof guard accepts direct-sale orders only. Reuse its other
-- protections (arrival, authenticated courier, own source, proof actor, iFood).
-- Fail closed if production differs from the inspected guard definition.
do $migration$
declare
  current_definition text;
  old_clause constant text := 'and pitacco_private.is_direct_delivery_receipt(o.receipt)';
begin
  select pg_catalog.pg_get_functiondef(
    'pitacco_private.require_courier_arrival_and_proof()'::pg_catalog.regprocedure
  ) into current_definition;
  if current_definition is null or pg_catalog.strpos(current_definition, old_clause) = 0 then
    raise exception 'Proof guard changed: inspect before deploying the no-code feature';
  end if;
  execute pg_catalog.replace(
    current_definition,
    old_clause,
    'and o.source=''proprio'''
  );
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
