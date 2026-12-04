-- Merchant order quotation preview. Reads only already-persisted production
-- quotes; no provider call, reservation, payment or dispatch is performed.
begin;
create or replace function public.pitacco_merchant_delivery_quote_preview(p_store uuid,p_order uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare f text;t timestamptz:=clock_timestamp();offers jsonb;eligible boolean;
begin
 if not coalesce(public.is_store_manager(p_store),false) or not pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Validate the exact order scope, not a browser-provided order or address.
 f:=pitacco_private.integration_hub_order_fingerprint(p_store,p_order);
 eligible:=exists(select 1 from pitacco_private.integration_effective_capabilities(p_store) c where c.capability='delivery.quote' and c.provider in ('lalamove','uber-direct'));
 if eligible and pitacco_private.integration_own_courier_available(p_store) then
  return jsonb_build_object('available',true,'operational',false,'ownPriority',true,'quotes','[]'::jsonb);
 end if;
 if not eligible then return jsonb_build_object('available',false,'operational',false,'quotes','[]'::jsonb);end if;
 if exists(select 1 from pitacco_private.integration_hub_dispatch where store_id=p_store and order_id=p_order and state<>'released') or exists(select 1 from public.deliveries where store_id=p_store and order_id=p_order and status<>'cancelada' and (status<>'pendente' or courier_id is not null or logistics_provider is distinct from 'loja')) then return jsonb_build_object('available',false,'operational',false,'quotes','[]'::jsonb);end if;
 select coalesce(jsonb_agg(jsonb_build_object('quoteId',q.id,'provider',q.provider,'vehicle',q.vehicle,'feeCents',q.fee_cents,'currency','BRL','durationMinutes',q.duration_minutes,'distanceMeters',q.provider_distance_meters,'expiresAt',floor(extract(epoch from q.expires_at)*1000)::bigint) order by q.fee_cents,q.id),'[]'::jsonb) into offers
 from (
 select distinct on (a.provider,a.vehicle) a.*
 from pitacco_private.integration_hub_quote a
 join pitacco_private.integration_provider_release r on r.provider=a.provider and r.revision=a.release_revision and r.connector_ready and r.production_approved and r.platform_enabled
 join pitacco_private.integration_store_connection c on c.store_id=a.store_id and c.provider=a.provider and c.revision=a.connection_revision and c.store_eligible and c.connected and c.credentials_verified and c.store_enabled and 'delivery.quote'=any(c.capabilities)
 join pitacco_private.integration_credential_vault v on v.store_id=a.store_id and v.provider=a.provider and v.environment=a.environment and v.revision=a.credential_revision and v.revoked_at is null
 where a.store_id=p_store and a.order_id=p_order and a.environment='production' and a.order_fingerprint=f and a.expires_at>t and a.provider in ('lalamove','uber-direct')
 and not exists(select 1 from pitacco_private.integration_credential_vault n where n.store_id=v.store_id and n.provider=v.provider and n.environment=v.environment and n.revision>v.revision)
 and ((a.provider='lalamove' and a.expires_at<=a.quoted_at+interval '5 minutes' and exists(select 1 from pitacco_private.integration_lalamove_merchant_setup s where s.store_id=a.store_id and s.environment='production' and s.credential_revision=a.credential_revision and s.account_fingerprint=a.account_reference)) or (a.provider='uber-direct' and a.expires_at<=a.quoted_at+interval '15 minutes' and exists(select 1 from pitacco_private.integration_uber_merchant_setup s where s.store_id=a.store_id and s.environment='production' and s.credential_revision=a.credential_revision and s.customer_id::text=a.account_reference)))
 and (a.route_basis_fingerprint is null or a.route_basis_fingerprint=(public.pitacco_delivery_hub_route_basis(p_store,p_order,auth.uid(),(auth.jwt()->>'session_id')::uuid)->>'basisFingerprint'))
 and not exists(select 1 from pitacco_private.integration_hub_dispatch d where d.quote_id=a.id)
 order by a.provider,a.vehicle,a.quoted_at desc,a.id
 ) q;
 return jsonb_build_object('available',true,'operational',false,'quotes',offers);
end $f$;
revoke all on function public.pitacco_merchant_delivery_quote_preview(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_merchant_delivery_quote_preview(uuid,uuid) to authenticated;
commit;
