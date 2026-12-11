-- Staged user-scoped courier context. Only newly admitted sandbox orders
-- after the separately authorized cutover may enter the courier endpoint.
begin;
create table if not exists pitacco_private.food99_courier_pilots(
 store_id uuid primary key references public.stores(id),
 enabled boolean not null default false,
 cutover_at timestamptz,
 check(not enabled or cutover_at is not null)
);
alter table pitacco_private.food99_courier_pilots enable row level security;
revoke all on pitacco_private.food99_courier_pilots from public,anon,authenticated,service_role;
create or replace function public.pitacco_99food_driver_context(p_delivery uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare d public.deliveries%rowtype; o public.orders%rowtype;
begin
 if auth.uid() is null or not public.pitacco_courier_session_ready() then
  raise exception 'Sessão não autorizada' using errcode='42501';
 end if;
 select src.* into d from public.deliveries src
 join public.couriers c on c.id=src.courier_id and c.store_id=src.store_id and c.active and c.user_id=auth.uid()
 where src.id=p_delivery and src.source='99food' and src.logistics_provider='loja';
 if not found then raise exception 'Entrega indisponível' using errcode='42501';end if;
 select p.* into o from public.orders p
 join pitacco_private.food99_courier_pilots g on g.store_id=p.store_id and g.enabled and p.created_at>=g.cutover_at
 where p.id=d.order_id and p.store_id=d.store_id and p.source='99food'
 and p.receipt->'is_test'='true'::jsonb and p.receipt->'test'='true'::jsonb
 and p.receipt->'provider_sandbox'='true'::jsonb and p.receipt->>'environment'='sandbox'
 and p.receipt->>'logistics'='loja';
 if not found then raise exception 'Entrega indisponível' using errcode='42501';end if;
 if d.status='entregue' and exists(select 1 from pitacco_private.food99_delivery_proofs p
 join pitacco_private.food99_action_journal j on j.id=p.journal_id and j.state='committed' and j.provider_status=600
 where p.delivery_id=d.id and p.actor_id=auth.uid() and p.courier_id=d.courier_id and p.confirmed_at=d.delivery_code_verified_at)
 then return jsonb_build_object('status','confirmed');end if;
 if d.status<>'retirada' or d.collected_at is null or d.arrived_at is null
 or o.status<>'accepted' or o.preparation_status<>'ready'
 or pitacco_private.courier_payment_details(o.receipt,o.gross)->>'state' is distinct from 'paid'
 or pitacco_private.courier_payment_details(o.receipt,o.gross)->>'received_by_courier' is distinct from 'true'
 or o.receipt->'courier_collection'->>'courier_id' is distinct from d.courier_id::text
 or pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked' is distinct from 'false'
 then raise exception 'Entrega não está pronta para confirmação' using errcode='42501';end if;
 return jsonb_build_object('status','ready','store_id',o.store_id,'order_id',o.id,'external_order_id',o.receipt->>'external_order_id');
end $$;
revoke all on function public.pitacco_99food_driver_context(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99food_driver_context(uuid) to authenticated;
notify pgrst,'reload schema';
commit;
