begin;
-- Preserve a valid marketplace point from the same order and tenant.
-- Do not change the delivery address, responsibility, state or payment.
create or replace function pitacco_private.ifood_original_delivery_point()
returns trigger language plpgsql security definer set search_path='' as $$
declare loc jsonb; la double precision; lo double precision;
begin
 if new.source is distinct from 'ifood' or new.logistics_provider is distinct from 'loja'
    or new.order_id is null or new.status in ('entregue','cancelada') then return new;end if;
 select o.receipt->'delivery_location' into loc from public.orders o
 where o.id=new.order_id and o.store_id=new.store_id and o.source='ifood';
 if jsonb_typeof(loc->'latitude')='number' and jsonb_typeof(loc->'longitude')='number' then
  -- Check numeric ranges before conversion, including malformed huge JSON numerics.
  if (loc->>'latitude')::numeric between -90 and 90 and (loc->>'longitude')::numeric between -180 and 180 then
   la:=(loc->>'latitude')::double precision;lo:=(loc->>'longitude')::double precision;
   if pitacco_private.group_geo_valid(la,lo) then new.latitude:=la;new.longitude:=lo;end if;
  end if;
 end if;
 return new;
end $$;
revoke all on function pitacco_private.ifood_original_delivery_point() from public,anon,authenticated,service_role;
drop trigger if exists zz_ifood_original_delivery_point on public.deliveries;
create trigger zz_ifood_original_delivery_point before insert or update of latitude,longitude,order_id,store_id,source,logistics_provider
 on public.deliveries for each row execute function pitacco_private.ifood_original_delivery_point();
-- Repair active orders only, and only where the saved official point is valid.
update public.deliveries d set latitude=(o.receipt#>>'{delivery_location,latitude}')::double precision,
 longitude=(o.receipt#>>'{delivery_location,longitude}')::double precision
 from public.orders o
 where o.id=d.order_id and o.store_id=d.store_id and o.source='ifood' and d.source='ifood'
 and d.logistics_provider='loja' and d.status not in ('entregue','cancelada')
 and case when jsonb_typeof(o.receipt#>'{delivery_location,latitude}')='number'
 and jsonb_typeof(o.receipt#>'{delivery_location,longitude}')='number' then
 (o.receipt#>>'{delivery_location,latitude}')::numeric between -90 and 90
 and (o.receipt#>>'{delivery_location,longitude}')::numeric between -180 and 180
 and ((o.receipt#>>'{delivery_location,latitude}')::numeric<>0 or (o.receipt#>>'{delivery_location,longitude}')::numeric<>0)
 and (d.latitude::numeric is distinct from (o.receipt#>>'{delivery_location,latitude}')::numeric
 or d.longitude::numeric is distinct from (o.receipt#>>'{delivery_location,longitude}')::numeric)
 else false end;
commit;
