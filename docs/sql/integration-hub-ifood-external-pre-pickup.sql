-- Staged: install only in the authorized shipping homologation environment.
-- Preserve the original POS external operation and its attempt/finish ledger.
begin;
-- Record only official return event identifiers, not a customer address,
-- financial decision, delivery code, or a synthetic reason for non-delivery.
create or replace function public.pitacco_ifood_shipping_test_return_event(p_id uuid,p_merchant uuid,p_order uuid,p_code text,p_at timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if not exists(select 1 from pitacco_private.ifood_merchants where merchant_id=p_merchant and test_only and enabled and credential is null) then return jsonb_build_object('handled',false);end if;
 if p_id is null or p_order is null or p_at is null or p_code is null or p_code not in ('DELIVERY_RETURNING_TO_ORIGIN','DELIVERY_RETURNED_TO_ORIGIN','DELIVERY_RETURN_CODE_REQUESTED') then raise exception 'Evento de devolução inválido' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shipping-external-operation:'||p_order::text,0));
 insert into pitacco_private.ifood_shipping_test_events(id,merchant_id,external_id,code,event_at) values(p_id,p_merchant,p_order,p_code,p_at) on conflict(id) do nothing;
 if not exists(select 1 from pitacco_private.ifood_shipping_test_events where id=p_id and merchant_id=p_merchant and external_id=p_order and code=p_code and event_at=p_at) then raise exception 'Evento divergente' using errcode='22023';end if;
 return jsonb_build_object('handled',true);
end $f$;
revoke all on function public.pitacco_ifood_shipping_test_return_event(uuid,uuid,uuid,text,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_ifood_shipping_test_return_event(uuid,uuid,uuid,text,timestamptz) to service_role;
-- Physical receipt is a local attestation, not an iFood code confirmation,
-- food-safety certification, financial settlement or dispatch release.
create table if not exists pitacco_private.ifood_shipping_external_return_receipts(
 external_id uuid primary key references pitacco_private.ifood_shipping_external_tests(external_id) on delete restrict,
 event_id uuid not null unique references pitacco_private.ifood_shipping_test_events(id) on delete restrict,
 actor_id uuid not null,
 package_condition text not null check(package_condition in ('apparently_intact','damaged','incomplete','not_assessed')),
 received_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.ifood_shipping_external_return_receipts enable row level security;
revoke all on pitacco_private.ifood_shipping_external_return_receipts from public,anon,authenticated,service_role;
create or replace function public.pitacco_ifood_shipping_external_return_receipt(p_store uuid,p_actor uuid,p_external uuid,p_condition text,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare ctx jsonb;mid uuid;ev uuid;r pitacco_private.ifood_shipping_external_return_receipts%rowtype;
begin
 if p_actor is null then raise exception 'Operador identificado obrigatório' using errcode='42501';end if;
 if p_confirmed is distinct from true or p_condition is null or p_condition not in ('apparently_intact','damaged','incomplete','not_assessed') then raise exception 'Confirme o recebimento físico e a condição do pacote' using errcode='22023';end if;
 ctx:=public.pitacco_ifood_shipping_test_context(p_store,p_actor,null);mid:=(ctx->>'merchant_id')::uuid;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shipping-external-operation:'||p_external::text,0));
 if not exists(select 1 from pitacco_private.ifood_shipping_external_tests x where x.external_id=p_external and x.store_id=p_store and x.merchant_id=mid and x.state='submitted') then raise exception 'Entrega externa de teste indisponível' using errcode='42501';end if;
 select id into ev from pitacco_private.ifood_shipping_test_events where merchant_id=mid and external_id=p_external and code='DELIVERY_RETURNED_TO_ORIGIN' and event_at<=clock_timestamp() order by event_at desc,id desc limit 1;
 if ev is null then raise exception 'Devolução ainda não confirmada pelo parceiro' using errcode='55000';end if;
 insert into pitacco_private.ifood_shipping_external_return_receipts(external_id,event_id,actor_id,package_condition) values(p_external,ev,p_actor,p_condition) on conflict(external_id) do nothing;
 select * into r from pitacco_private.ifood_shipping_external_return_receipts where external_id=p_external;
 if r.package_condition is distinct from p_condition then raise exception 'Recebimento já registrado com outra condição' using errcode='55000';end if;
 return jsonb_build_object('received',true,'package_condition',r.package_condition,'received_at',r.received_at,'allow_new_dispatch',false);
end $f$;
revoke all on function public.pitacco_ifood_shipping_external_return_receipt(uuid,uuid,uuid,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_ifood_shipping_external_return_receipt(uuid,uuid,uuid,text,boolean) to service_role;
create or replace function public.pitacco_ifood_shipping_external_cancel_pre_pickup(p_store uuid,p_actor uuid,p_external uuid,p_action text,p_data jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare ctx jsonb;mid uuid;j jsonb;eligible boolean;return_state text;receipt jsonb;
begin
 ctx:=public.pitacco_ifood_shipping_test_context(p_store,p_actor,null);mid:=(ctx->>'merchant_id')::uuid;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shipping-external-operation:'||p_external::text,0));
 if not exists(select 1 from pitacco_private.ifood_shipping_external_tests x where x.external_id=p_external and x.store_id=p_store and x.merchant_id=mid and x.state='submitted') then raise exception 'Pedido externo de teste indisponível' using errcode='42501';end if;
 j:=public.pitacco_ifood_shipping_external_operation(p_store,p_actor,p_external,'status','{}'::jsonb);
 -- Any evidence of transit, delivery or return is disqualifying, even if a
 -- later or out-of-order callback reports an earlier stage. Unknown is closed.
 eligible:=j->>'terminal' is null and j->>'cancel_state' in ('none','rejected','failed') and j->>'address_state' not in ('requesting','submitted','uncertain')
 and exists(select 1 from pitacco_private.ifood_shipping_test_events e where e.merchant_id=mid and e.external_id=p_external and e.code in ('REQUEST_DRIVER','REQUEST_DRIVER_SUCCESS','ASSIGN_DRIVER') and e.event_at<=clock_timestamp())
 and not exists(select 1 from pitacco_private.ifood_shipping_test_events e where e.merchant_id=mid and e.external_id=p_external and e.code in ('DELIVERY_IN_TRANSIT','DELIVERY_CONCLUDED','DELIVERY_DROP_CODE_REQUESTED','DELIVERY_RETURNING_TO_ORIGIN','DELIVERY_RETURNED_TO_ORIGIN','DELIVERY_RETURN_CODE_REQUESTED','CANCELLED','DELIVERY_CANCELLED'));
 -- A returned event is terminal for this return projection. Older delayed
 -- events cannot regress it to returning. Physical receipt remains a separate
 -- store check; never authorize reallocation here.
 return_state:=case
  when exists(select 1 from pitacco_private.ifood_shipping_test_events where merchant_id=mid and external_id=p_external and code='DELIVERY_RETURNED_TO_ORIGIN') then 'returned'
  when exists(select 1 from pitacco_private.ifood_shipping_test_events where merchant_id=mid and external_id=p_external and code='DELIVERY_RETURN_CODE_REQUESTED') then 'return_code_requested'
  when exists(select 1 from pitacco_private.ifood_shipping_test_events where merchant_id=mid and external_id=p_external and code='DELIVERY_RETURNING_TO_ORIGIN') then 'returning'
  else 'none' end;
 select jsonb_build_object('received',true,'package_condition',r.package_condition,'received_at',r.received_at) into receipt from pitacco_private.ifood_shipping_external_return_receipts r where r.external_id=p_external;
 if p_action='status' then return j||jsonb_build_object('pre_pickup_eligible',eligible,'return_state',return_state,'return_receipt',receipt,'allow_new_dispatch',false);end if;
 if p_action<>'claim' or p_data->>'action' is distinct from 'cancel' or p_data->>'package_at_store' is distinct from 'true' or eligible is distinct from true then raise exception 'Cancelamento antes da coleta indisponível' using errcode='55000';end if;
 return public.pitacco_ifood_shipping_external_operation(p_store,p_actor,p_external,'claim',p_data);
end $f$;
revoke all on function public.pitacco_ifood_shipping_external_cancel_pre_pickup(uuid,uuid,uuid,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_ifood_shipping_external_cancel_pre_pickup(uuid,uuid,uuid,text,jsonb) to service_role;
commit;
