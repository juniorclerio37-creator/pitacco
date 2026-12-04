-- Delivery Hub ledger: real order/store binding, private offers and one open partner reservation.
-- Staged: no provider call, no mutation of the sale, no integration with legacy dispatch yet.
begin;
create table if not exists pitacco_private.integration_hub_quote(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id) on delete restrict,
 order_id uuid not null references public.orders(id) on delete restrict,
 provider text not null check(provider in ('lalamove','uber-direct','99entrega','ifood-shipping')),
 environment text not null check(environment in ('sandbox','production')),
 account_reference text not null check(account_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 credential_revision bigint not null check(credential_revision>0),
 connection_revision bigint not null check(connection_revision>0),
 release_revision bigint not null check(release_revision>0),
 route_revision bigint not null check(route_revision>0),
 order_fingerprint text not null check(order_fingerprint ~ '^[0-9a-f]{64}$'),
 route_meters integer not null check(route_meters between 1 and 7000),
 provider_quote text not null check(provider_quote ~ '^[A-Za-z0-9_-]{1,160}$'),
 external_reference text not null check(external_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 vehicle text not null check(vehicle in ('bike','moto')),
 fee_cents bigint not null check(fee_cents between 0 and 9007199254740991),
 duration_minutes integer check(duration_minutes>=0),
 provider_distance_meters integer check(provider_distance_meters between 1 and 7000),
 quoted_at timestamptz not null,expires_at timestamptz not null,
 -- Private, provider-specific continuation payload (e.g. Lalamove stop IDs).
 -- Do not put credentials, tokens, customer names, addresses or raw responses here.
 continuation jsonb not null default '{}' check(jsonb_typeof(continuation)='object' and octet_length(continuation::text)<=4096),
 check(expires_at>quoted_at and expires_at<=quoted_at+interval '24 hours'),
 check(vehicle<>'bike' or (route_meters<=3000 and coalesce(provider_distance_meters,route_meters)<=3000)),
 unique(store_id,provider,environment,account_reference,credential_revision,provider_quote)
);
create index if not exists integration_hub_quote_order on pitacco_private.integration_hub_quote(store_id,order_id,expires_at desc);
alter table pitacco_private.integration_hub_quote enable row level security;
revoke all on pitacco_private.integration_hub_quote from public,anon,authenticated,service_role;
create table if not exists pitacco_private.integration_hub_dispatch(
 id uuid primary key default gen_random_uuid(),
 quote_id uuid not null unique references pitacco_private.integration_hub_quote(id) on delete restrict,
 store_id uuid not null references public.stores(id) on delete restrict,
 order_id uuid not null references public.orders(id) on delete restrict,
 actor_id uuid not null,
 environment text not null check(environment in ('sandbox','production')),
 provider text not null check(provider in ('lalamove','uber-direct','99entrega','ifood-shipping')),
 fee_cents bigint not null check(fee_cents>=0),
 state text not null default 'reserved' check(state in ('reserved','sending','submitted','uncertain','released')),
 provider_reference text check(provider_reference ~ '^[A-Za-z0-9_-]{1,160}$'),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 check(state<>'submitted' or provider_reference is not null)
);
-- Cross-provider exclusion. A timed-out or uncertain submission never frees this slot.
create unique index if not exists integration_hub_dispatch_open on pitacco_private.integration_hub_dispatch(order_id,environment) where state<>'released';
alter table pitacco_private.integration_hub_dispatch enable row level security;
revoke all on pitacco_private.integration_hub_dispatch from public,anon,authenticated,service_role;
-- Initial scope deliberately limited to store-origin delivery orders. Marketplace-
-- managed delivery, dine-in, counter and pickup are not inferred from loose labels.
-- Hash the complete row rather than guessing which legacy columns encode route changes.
create or replace function pitacco_private.integration_hub_order_fingerprint(p_store uuid,p_order uuid)
returns text language plpgsql set search_path='' set timezone='UTC' as $f$
declare o public.orders%rowtype;
begin
 select * into o from public.orders where id=p_order and store_id=p_store and status='accepted' and source='proprio' and channel='Delivery próprio' for share;
 if not found then raise exception 'Pedido indisponível' using errcode='42501';end if;
 return encode(sha256(convert_to(to_jsonb(o)::text,'UTF8')),'hex');
end $f$;
revoke all on function pitacco_private.integration_hub_order_fingerprint(uuid,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_delivery_hub_snapshot(p_store uuid,p_order uuid)
returns text language sql security definer set search_path='' as $f$
 select pitacco_private.integration_hub_order_fingerprint(p_store,p_order)
$f$;
revoke all on function public.pitacco_delivery_hub_snapshot(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_snapshot(uuid,uuid) to service_role;
-- Persist exactly the current active release/connection and merchant credential.
-- Lock order: order, provider release, connection, vault. No live API call here.
create or replace function pitacco_private.integration_hub_quote_scope(p_store uuid,p_order uuid,p_provider text,p_environment text,p_credential bigint,p_connection bigint,p_release bigint,p_fingerprint text,p_capability text)
returns bigint language plpgsql set search_path='' as $f$
declare r pitacco_private.integration_provider_release%rowtype;
begin
 if p_environment is null or p_environment not in ('sandbox','production') or p_provider is null or p_provider not in ('lalamove','uber-direct','99entrega','ifood-shipping') or p_capability is null or p_capability not in ('delivery.quote','delivery.dispatch') then raise exception 'Escopo inválido' using errcode='22023';end if;
 if pitacco_private.integration_hub_order_fingerprint(p_store,p_order) is distinct from p_fingerprint then raise exception 'Pedido alterado' using errcode='40001';end if;
 select * into r from pitacco_private.integration_provider_release where provider=p_provider and connector_ready and production_approved and platform_enabled for share;
 if not found or (p_release is not null and r.revision<>p_release) then raise exception 'Liberação alterada' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_store_connection where store_id=p_store and provider=p_provider and revision=p_connection and store_eligible and connected and credentials_verified and store_enabled and p_capability=any(capabilities) for share;
 if not found then raise exception 'Conexão indisponível' using errcode='42501';end if;
 perform 1 from pitacco_private.integration_credential_vault v where v.provider=p_provider and v.environment=p_environment and v.store_id=p_store and v.revision=p_credential and v.revoked_at is null
 and not exists(select 1 from pitacco_private.integration_credential_vault n where n.store_id=v.store_id and n.provider=v.provider and n.environment=v.environment and n.revision>v.revision) for share;
 if not found then raise exception 'Credencial indisponível' using errcode='42501';end if;
 return r.revision;
end $f$;
revoke all on function pitacco_private.integration_hub_quote_scope(uuid,uuid,text,text,bigint,bigint,bigint,text,text) from public,anon,authenticated,service_role;
-- Trusted persistence of a batch, in input order, in one transaction.
-- Actor authorization and route/account verification occur before this service RPC.
create or replace function public.pitacco_delivery_hub_quote_record(p_store uuid,p_order uuid,p_environment text,p_fingerprint text,p_route_revision bigint,p_route_meters integer,p_quotes jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare q jsonb; v pitacco_private.integration_hub_quote%rowtype;r bigint;result jsonb:='[]'::jsonb;t timestamptz:=clock_timestamp();
begin
 if p_environment is null or p_environment not in ('sandbox','production') or p_quotes is null or jsonb_typeof(p_quotes)<>'array' then raise exception 'Cotações inválidas' using errcode='22023';end if;
 if jsonb_array_length(p_quotes) not between 1 and 64 or p_route_revision is null or p_route_revision<1 or p_route_meters is null or p_route_meters not between 1 and 7000 then raise exception 'Cotações inválidas' using errcode='22023';end if;
 if pitacco_private.integration_hub_order_fingerprint(p_store,p_order) is distinct from p_fingerprint then raise exception 'Pedido alterado' using errcode='40001';end if;
 for q in select value from jsonb_array_elements(p_quotes) loop
  if q->>'storeId' is distinct from p_store::text or q->>'orderId' is distinct from p_order::text or (q->>'routeRevision')::bigint is distinct from p_route_revision or q->>'environment' is distinct from p_environment or q->>'releaseRevision' is null or q->>'currency' is distinct from 'BRL' or q->>'vehicleVerified' is distinct from 'true' then raise exception 'Cotação divergente' using errcode='22023';end if;
  r:=pitacco_private.integration_hub_quote_scope(p_store,p_order,q->>'provider',q->>'environment',(q->>'credentialRevision')::bigint,(q->>'connectionRevision')::bigint,(q->>'releaseRevision')::bigint,p_fingerprint,'delivery.quote');
  if (q ? 'serviceType' and (jsonb_typeof(q->'serviceType')<>'string' or q->>'serviceType' !~ '^[A-Za-z0-9_-]{1,160}floor(extract(epoch from t+interval '1 minute')*1000) or (q->>'expiresAt')::bigint<=floor(extract(epoch from t)*1000) then raise exception 'Cotação vencida' using errcode='22023';end if;
  insert into pitacco_private.integration_hub_quote(store_id,order_id,provider,environment,account_reference,credential_revision,connection_revision,release_revision,route_revision,order_fingerprint,route_meters,provider_quote,external_reference,vehicle,fee_cents,duration_minutes,provider_distance_meters,quoted_at,expires_at,continuation)
  values(p_store,p_order,q->>'provider',q->>'environment',q->>'accountReference',(q->>'credentialRevision')::bigint,(q->>'connectionRevision')::bigint,r,p_route_revision,p_fingerprint,p_route_meters,q->>'estimateId',q->>'externalOrderId',q->>'vehicle',(q->>'feeCents')::bigint,(q->>'durationMinutes')::integer,(q->>'distanceMeters')::integer,to_timestamp((q->>'createdAt')::double precision/1000),to_timestamp((q->>'expiresAt')::double precision/1000),jsonb_strip_nulls(jsonb_build_object('serviceType',q->'serviceType','stopIds',q->'stopIds')))
  returning * into v;
  result:=result||jsonb_build_array(jsonb_build_object('quoteId',v.id));
 end loop;
 return result;
end $f$;
revoke all on function public.pitacco_delivery_hub_quote_record(uuid,uuid,text,text,bigint,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_quote_record(uuid,uuid,text,text,bigint,integer,jsonb) to service_role;
-- Explicit manager confirmation. Reservation only; never sends a provider request.
-- Do not expose this operation in the live UI until legacy/own dispatch shares the lock.
create or replace function public.pitacco_delivery_hub_reserve(p_store uuid,p_order uuid,p_quote uuid,p_confirmed_fee bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare q pitacco_private.integration_hub_quote%rowtype;d pitacco_private.integration_hub_dispatch%rowtype;
begin
 if p_store is null or p_order is null or auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Serialize all partner choices for an order. Reconciliation must use the same key.
 perform pg_advisory_xact_lock(hashtextextended('delivery-hub:'||p_order::text,0));
 select * into q from pitacco_private.integration_hub_quote where id=p_quote and store_id=p_store and order_id=p_order for update;
 if not found then raise exception 'Cotação indisponível' using errcode='42501';end if;
 if q.expires_at<=clock_timestamp() or q.fee_cents is distinct from p_confirmed_fee then raise exception 'Cotação vencida ou preço alterado' using errcode='22023';end if;
 perform pitacco_private.integration_hub_quote_scope(p_store,p_order,q.provider,q.environment,q.credential_revision,q.connection_revision,q.release_revision,q.order_fingerprint,'delivery.dispatch');
 -- For now fail closed if any legacy active delivery is present; real dispatch
 -- integration must coordinate the same lock with the existing delivery workflow.
 if exists(select 1 from public.deliveries where order_id=p_order and store_id=p_store and status<>'cancelada') then raise exception 'Entrega existente' using errcode='55000';end if;
 insert into pitacco_private.integration_hub_dispatch(quote_id,store_id,order_id,actor_id,environment,provider,fee_cents) values(q.id,q.store_id,q.order_id,auth.uid(),q.environment,q.provider,q.fee_cents)
 on conflict do nothing returning * into d;
 if not found then raise exception 'Já existe contratação reservada; consulte a situação' using errcode='23505';end if;
 return jsonb_build_object('reservationId',d.id,'state',d.state,'provider',d.provider,'feeCents',d.fee_cents,'operational',false);
end $f$;
revoke all on function public.pitacco_delivery_hub_reserve(uuid,uuid,uuid,bigint) from public,anon,authenticated,service_role;
-- No authenticated grant yet: the function is staged and unavailable from production UI.
-- Cancellation of a reservation that never began sending is safe. There is no
-- release path for submitted/uncertain deliveries until verified reconciliation.
create or replace function public.pitacco_delivery_hub_release_unsent(p_store uuid,p_order uuid,p_reservation uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtextextended('delivery-hub:'||p_order::text,0));
 update pitacco_private.integration_hub_dispatch set state='released',updated_at=clock_timestamp()
 where id=p_reservation and store_id=p_store and order_id=p_order and state='reserved';
 if not found then raise exception 'Reserva não liberável' using errcode='55000';end if;
 return jsonb_build_object('released',true);
end $f$;
revoke all on function public.pitacco_delivery_hub_release_unsent(uuid,uuid,uuid) from public,anon,authenticated,service_role;
commit;
)) or (q ? 'stopIds' and (jsonb_typeof(q->'stopIds')<>'array')) then raise exception 'Dados de continuação inválidos' using errcode='22023';end if;
  if q ? 'stopIds' then
   if jsonb_array_length(q->'stopIds')<>2 or exists(select 1 from jsonb_array_elements(q->'stopIds') s where jsonb_typeof(s)<>'string' or (s#>>'{}') !~ '^[A-Za-z0-9_-]{1,160}floor(extract(epoch from t+interval '1 minute')*1000) or (q->>'expiresAt')::bigint<=floor(extract(epoch from t)*1000) then raise exception 'Cotação vencida' using errcode='22023';end if;
  insert into pitacco_private.integration_hub_quote(store_id,order_id,provider,environment,account_reference,credential_revision,connection_revision,release_revision,route_revision,order_fingerprint,route_meters,provider_quote,external_reference,vehicle,fee_cents,duration_minutes,provider_distance_meters,quoted_at,expires_at,continuation)
  values(p_store,p_order,q->>'provider',q->>'environment',q->>'accountReference',(q->>'credentialRevision')::bigint,(q->>'connectionRevision')::bigint,r,p_route_revision,p_fingerprint,p_route_meters,q->>'estimateId',q->>'externalOrderId',q->>'vehicle',(q->>'feeCents')::bigint,(q->>'durationMinutes')::integer,(q->>'distanceMeters')::integer,to_timestamp((q->>'createdAt')::double precision/1000),to_timestamp((q->>'expiresAt')::double precision/1000),jsonb_strip_nulls(jsonb_build_object('serviceType',q->'serviceType','stopIds',q->'stopIds')))
  returning * into v;
  result:=result||jsonb_build_array(jsonb_build_object('quoteId',v.id));
 end loop;
 return result;
end $f$;
revoke all on function public.pitacco_delivery_hub_quote_record(uuid,uuid,text,text,bigint,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_quote_record(uuid,uuid,text,text,bigint,integer,jsonb) to service_role;
-- Explicit manager confirmation. Reservation only; never sends a provider request.
-- Do not expose this operation in the live UI until legacy/own dispatch shares the lock.
create or replace function public.pitacco_delivery_hub_reserve(p_store uuid,p_order uuid,p_quote uuid,p_confirmed_fee bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare q pitacco_private.integration_hub_quote%rowtype;d pitacco_private.integration_hub_dispatch%rowtype;
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Serialize all partner choices for an order. Reconciliation must use the same key.
 perform pg_advisory_xact_lock(hashtextextended('delivery-hub:'||p_order::text,0));
 select * into q from pitacco_private.integration_hub_quote where id=p_quote and store_id=p_store and order_id=p_order for update;
 if not found then raise exception 'Cotação indisponível' using errcode='42501';end if;
 if q.expires_at<=clock_timestamp() or q.fee_cents is distinct from p_confirmed_fee then raise exception 'Cotação vencida ou preço alterado' using errcode='22023';end if;
 perform pitacco_private.integration_hub_quote_scope(p_store,p_order,q.provider,q.environment,q.credential_revision,q.connection_revision,q.release_revision,q.order_fingerprint,'delivery.dispatch');
 -- For now fail closed if any legacy active delivery is present; real dispatch
 -- integration must coordinate the same lock with the existing delivery workflow.
 if exists(select 1 from public.deliveries where order_id=p_order and store_id=p_store and status<>'cancelada') then raise exception 'Entrega existente' using errcode='55000';end if;
 insert into pitacco_private.integration_hub_dispatch(quote_id,store_id,order_id,actor_id,environment,provider,fee_cents) values(q.id,q.store_id,q.order_id,auth.uid(),q.environment,q.provider,q.fee_cents)
 on conflict do nothing returning * into d;
 if not found then raise exception 'Já existe contratação reservada; consulte a situação' using errcode='23505';end if;
 return jsonb_build_object('reservationId',d.id,'state',d.state,'provider',d.provider,'feeCents',d.fee_cents,'operational',false);
end $f$;
revoke all on function public.pitacco_delivery_hub_reserve(uuid,uuid,uuid,bigint) from public,anon,authenticated,service_role;
-- No authenticated grant yet: the function is staged and unavailable from production UI.
-- Cancellation of a reservation that never began sending is safe. There is no
-- release path for submitted/uncertain deliveries until verified reconciliation.
create or replace function public.pitacco_delivery_hub_release_unsent(p_store uuid,p_order uuid,p_reservation uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtextextended('delivery-hub:'||p_order::text,0));
 update pitacco_private.integration_hub_dispatch set state='released',updated_at=clock_timestamp()
 where id=p_reservation and store_id=p_store and order_id=p_order and state='reserved';
 if not found then raise exception 'Reserva não liberável' using errcode='55000';end if;
 return jsonb_build_object('released',true);
end $f$;
revoke all on function public.pitacco_delivery_hub_release_unsent(uuid,uuid,uuid) from public,anon,authenticated,service_role;
commit;
) then raise exception 'Paradas inválidas' using errcode='22023';end if;
  end if;
  if (q->>'createdAt')::bigint>floor(extract(epoch from t+interval '1 minute')*1000) or (q->>'expiresAt')::bigint<=floor(extract(epoch from t)*1000) then raise exception 'Cotação vencida' using errcode='22023';end if;
  insert into pitacco_private.integration_hub_quote(store_id,order_id,provider,environment,account_reference,credential_revision,connection_revision,release_revision,route_revision,order_fingerprint,route_meters,provider_quote,external_reference,vehicle,fee_cents,duration_minutes,provider_distance_meters,quoted_at,expires_at,continuation)
  values(p_store,p_order,q->>'provider',q->>'environment',q->>'accountReference',(q->>'credentialRevision')::bigint,(q->>'connectionRevision')::bigint,r,p_route_revision,p_fingerprint,p_route_meters,q->>'estimateId',q->>'externalOrderId',q->>'vehicle',(q->>'feeCents')::bigint,(q->>'durationMinutes')::integer,(q->>'distanceMeters')::integer,to_timestamp((q->>'createdAt')::double precision/1000),to_timestamp((q->>'expiresAt')::double precision/1000),jsonb_strip_nulls(jsonb_build_object('serviceType',q->'serviceType','stopIds',q->'stopIds')))
  returning * into v;
  result:=result||jsonb_build_array(jsonb_build_object('quoteId',v.id));
 end loop;
 return result;
end $f$;
revoke all on function public.pitacco_delivery_hub_quote_record(uuid,uuid,text,text,bigint,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_delivery_hub_quote_record(uuid,uuid,text,text,bigint,integer,jsonb) to service_role;
-- Explicit manager confirmation. Reservation only; never sends a provider request.
-- Do not expose this operation in the live UI until legacy/own dispatch shares the lock.
create or replace function public.pitacco_delivery_hub_reserve(p_store uuid,p_order uuid,p_quote uuid,p_confirmed_fee bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare q pitacco_private.integration_hub_quote%rowtype;d pitacco_private.integration_hub_dispatch%rowtype;
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 -- Serialize all partner choices for an order. Reconciliation must use the same key.
 perform pg_advisory_xact_lock(hashtextextended('delivery-hub:'||p_order::text,0));
 select * into q from pitacco_private.integration_hub_quote where id=p_quote and store_id=p_store and order_id=p_order for update;
 if not found then raise exception 'Cotação indisponível' using errcode='42501';end if;
 if q.expires_at<=clock_timestamp() or q.fee_cents is distinct from p_confirmed_fee then raise exception 'Cotação vencida ou preço alterado' using errcode='22023';end if;
 perform pitacco_private.integration_hub_quote_scope(p_store,p_order,q.provider,q.environment,q.credential_revision,q.connection_revision,q.release_revision,q.order_fingerprint,'delivery.dispatch');
 -- For now fail closed if any legacy active delivery is present; real dispatch
 -- integration must coordinate the same lock with the existing delivery workflow.
 if exists(select 1 from public.deliveries where order_id=p_order and store_id=p_store and status<>'cancelada') then raise exception 'Entrega existente' using errcode='55000';end if;
 insert into pitacco_private.integration_hub_dispatch(quote_id,store_id,order_id,actor_id,environment,provider,fee_cents) values(q.id,q.store_id,q.order_id,auth.uid(),q.environment,q.provider,q.fee_cents)
 on conflict do nothing returning * into d;
 if not found then raise exception 'Já existe contratação reservada; consulte a situação' using errcode='23505';end if;
 return jsonb_build_object('reservationId',d.id,'state',d.state,'provider',d.provider,'feeCents',d.fee_cents,'operational',false);
end $f$;
revoke all on function public.pitacco_delivery_hub_reserve(uuid,uuid,uuid,bigint) from public,anon,authenticated,service_role;
-- No authenticated grant yet: the function is staged and unavailable from production UI.
-- Cancellation of a reservation that never began sending is safe. There is no
-- release path for submitted/uncertain deliveries until verified reconciliation.
create or replace function public.pitacco_delivery_hub_release_unsent(p_store uuid,p_order uuid,p_reservation uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtextextended('delivery-hub:'||p_order::text,0));
 update pitacco_private.integration_hub_dispatch set state='released',updated_at=clock_timestamp()
 where id=p_reservation and store_id=p_store and order_id=p_order and state='reserved';
 if not found then raise exception 'Reserva não liberável' using errcode='55000';end if;
 return jsonb_build_object('released',true);
end $f$;
revoke all on function public.pitacco_delivery_hub_release_unsent(uuid,uuid,uuid) from public,anon,authenticated,service_role;
commit;
