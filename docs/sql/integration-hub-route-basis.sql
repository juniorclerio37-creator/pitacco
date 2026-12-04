-- Private quote routing basis. Never accept coordinates or distance from the
-- merchant browser. Original checkout quote identifies the exact delivery point;
-- its distance_m is NOT reused, since circle/polygon pricing may be geometric.
begin;
-- Conservatively prioritize every active own-fleet courier marked available.
-- Do not infer trip capacity from GPS, price or number of deliveries. The
-- existing allocation/grouping workflow remains authoritative.
create or replace function pitacco_private.integration_own_courier_available(p_store uuid)
returns boolean language sql stable set search_path='' as $f$
 select exists(select 1 from public.couriers c
 where c.store_id=p_store and c.fleet_type='propria' and c.active is true and c.available is true)
$f$;
revoke all on function pitacco_private.integration_own_courier_available(uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_delivery_hub_route_basis(p_store uuid,p_order uuid,p_actor uuid,p_session uuid)
returns jsonb language plpgsql security definer set search_path='' set timezone='UTC' as $f$
declare o public.orders%rowtype;s public.stores%rowtype;q public.pitacco_delivery_route_quotes%rowtype;f text;a text;origin jsonb;destination jsonb;basis text;
begin
 if not pitacco_private.integration_lalamove_manager_allowed(p_store,p_actor,p_session::text) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into o from public.orders where id=p_order and store_id=p_store and status='accepted' and preparation_status='ready' and source='proprio' and channel='Delivery próprio' and receipt->>'logistics'='loja' and request_id is not null for share;
 if not found then return null;end if;
 if pitacco_private.integration_own_courier_available(p_store) then return null;end if;
 if not exists(select 1 from pitacco_private.integration_effective_capabilities(p_store) where capability='delivery.quote' and provider in ('lalamove','uber-direct')) then return null;end if;
 if exists(select 1 from pitacco_private.integration_hub_dispatch where order_id=p_order and state<>'released') or exists(select 1 from public.deliveries where order_id=p_order and store_id=p_store and status<>'cancelada' and (status<>'pendente' or courier_id is not null or logistics_provider is distinct from 'loja')) then return null;end if;
 select * into s from public.stores where id=p_store for share;
 if not found or not coalesce(pitacco_private.group_geo_valid(s.latitude,s.longitude),false) or nullif(btrim(s.address),'') is null or nullif(btrim(s.address_number),'') is null or nullif(btrim(s.city),'') is null or s.state is null or s.state !~ '^[A-Z]{2}$' then return null;end if;
 a:=trim(o.receipt->>'address');
 if a is null or length(a) not between 5 and 400 then return null;end if;
 select * into q from public.pitacco_delivery_route_quotes where store_id=p_store and request_id=o.request_id and destination_address=a and created_at<=o.created_at and expires_at>o.created_at for share;
 if not found or not coalesce(pitacco_private.group_geo_valid(q.destination_latitude,q.destination_longitude),false) or jsonb_typeof(o.receipt#>'{delivery_location,latitude}') is distinct from 'number' or jsonb_typeof(o.receipt#>'{delivery_location,longitude}') is distinct from 'number' then return null;end if;
 if (o.receipt#>>'{delivery_location,latitude}')::numeric is distinct from q.destination_latitude::numeric or (o.receipt#>>'{delivery_location,longitude}')::numeric is distinct from q.destination_longitude::numeric then return null;end if;
 f:=pitacco_private.integration_hub_order_fingerprint(p_store,p_order);
 origin:=jsonb_build_object('address',concat_ws(', ',s.address,s.address_number,nullif(s.neighborhood,''),s.city,s.state,nullif(s.postal_code,''),'Brasil'),'lat',s.latitude,'lng',s.longitude,'city',s.city,'state',s.state);
 destination:=jsonb_build_object('address',a,'lat',q.destination_latitude,'lng',q.destination_longitude);
 basis:=encode(sha256(convert_to(jsonb_build_object('orderFingerprint',f,'origin',origin,'destination',destination,'checkoutQuote',q.id)::text,'UTF8')),'hex');
 return jsonb_build_object('storeId',p_store,'orderId',p_order,'orderFingerprint',f,'basisFingerprint',basis,'origin',origin,'destination',destination);
end $f$;
revoke all on function public.pitacco_delivery_hub_route_basis(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_route_basis(uuid,uuid,uuid,uuid) to service_role;
-- Atomically revalidate the current store pin, checkout point, session and
-- order fingerprint before accepting any partner-measured quote.
create or replace function public.pitacco_delivery_hub_partner_quote_record(p_store uuid,p_order uuid,p_environment text,p_actor uuid,p_session uuid,p_fingerprint text,p_basis text,p_route_revision bigint,p_quotes jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare b jsonb;result jsonb;
begin
 b:=public.pitacco_delivery_hub_route_basis(p_store,p_order,p_actor,p_session);
 if b is null or b->>'basisFingerprint' is distinct from p_basis or b->>'orderFingerprint' is distinct from p_fingerprint then raise exception 'Endereço ou pedido alterado' using errcode='40001';end if;
 result:=public.pitacco_delivery_hub_quote_record(p_store,p_order,p_environment,p_fingerprint,p_route_revision,null,p_quotes);
 update pitacco_private.integration_hub_quote q set route_basis_fingerprint=p_basis
 where q.store_id=p_store and q.order_id=p_order and q.id in (select (x->>'quoteId')::uuid from jsonb_array_elements(result) x);
 return result;
end $f$;
revoke all on function public.pitacco_delivery_hub_partner_quote_record(uuid,uuid,text,uuid,uuid,text,text,bigint,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_partner_quote_record(uuid,uuid,text,uuid,uuid,text,text,bigint,jsonb) to service_role;
commit;
