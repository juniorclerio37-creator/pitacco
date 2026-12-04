-- Staged: install only in the authorized shipping homologation environment.
-- Preserve the original POS external operation and its attempt/finish ledger.
begin;
create or replace function public.pitacco_ifood_shipping_external_cancel_pre_pickup(p_store uuid,p_actor uuid,p_external uuid,p_action text,p_data jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare ctx jsonb;mid uuid;j jsonb;eligible boolean;
begin
 ctx:=public.pitacco_ifood_shipping_test_context(p_store,p_actor,null);mid:=(ctx->>'merchant_id')::uuid;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shipping-external-operation:'||p_external::text,0));
 if not exists(select 1 from pitacco_private.ifood_shipping_external_tests x where x.external_id=p_external and x.store_id=p_store and x.merchant_id=mid and x.state='submitted') then raise exception 'Pedido externo de teste indisponível' using errcode='42501';end if;
 j:=public.pitacco_ifood_shipping_external_operation(p_store,p_actor,p_external,'status','{}'::jsonb);
 -- Any evidence of transit, delivery or return is disqualifying, even if a
 -- later or out-of-order callback reports an earlier stage. Unknown is closed.
 eligible:=j->>'terminal' is null and j->>'cancel_state' in ('none','rejected','failed') and j->>'address_state' not in ('requesting','submitted','uncertain')
 and exists(select 1 from pitacco_private.ifood_shipping_test_events e where e.merchant_id=mid and e.external_id=p_external and e.code in ('REQUEST_DRIVER','REQUEST_DRIVER_SUCCESS','ASSIGN_DRIVER') and e.event_at<=clock_timestamp())
 and not exists(select 1 from pitacco_private.ifood_shipping_test_events e where e.merchant_id=mid and e.external_id=p_external and e.code in ('DELIVERY_IN_TRANSIT','DELIVERY_CONCLUDED','DELIVERY_DROP_CODE_REQUESTED','DELIVERY_RETURNING_TO_ORIGIN','DELIVERY_RETURNED_TO_ORIGIN','CANCELLED','DELIVERY_CANCELLED'));
 if p_action='status' then return j||jsonb_build_object('pre_pickup_eligible',eligible);end if;
 if p_action<>'claim' or p_data->>'action' is distinct from 'cancel' or p_data->>'package_at_store' is distinct from 'true' or eligible is distinct from true then raise exception 'Cancelamento antes da coleta indisponível' using errcode='55000';end if;
 return public.pitacco_ifood_shipping_external_operation(p_store,p_actor,p_external,'claim',p_data);
end $f$;
revoke all on function public.pitacco_ifood_shipping_external_cancel_pre_pickup(uuid,uuid,uuid,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_ifood_shipping_external_cancel_pre_pickup(uuid,uuid,uuid,text,jsonb) to service_role;
commit;
