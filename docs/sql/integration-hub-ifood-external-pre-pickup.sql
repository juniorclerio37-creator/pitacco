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
create or replace function public.pitacco_ifood_shipping_external_cancel_pre_pickup(p_store uuid,p_actor uuid,p_external uuid,p_action text,p_data jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare ctx jsonb;mid uuid;j jsonb;eligible boolean;return_state text;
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
 if p_action='status' then return j||jsonb_build_object('pre_pickup_eligible',eligible,'return_state',return_state,'allow_new_dispatch',false);end if;
 if p_action<>'claim' or p_data->>'action' is distinct from 'cancel' or p_data->>'package_at_store' is distinct from 'true' or eligible is distinct from true then raise exception 'Cancelamento antes da coleta indisponível' using errcode='55000';end if;
 return public.pitacco_ifood_shipping_external_operation(p_store,p_actor,p_external,'claim',p_data);
end $f$;
revoke all on function public.pitacco_ifood_shipping_external_cancel_pre_pickup(uuid,uuid,uuid,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_ifood_shipping_external_cancel_pre_pickup(uuid,uuid,uuid,text,jsonb) to service_role;
commit;
