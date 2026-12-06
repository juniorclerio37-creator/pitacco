-- Recuperação de pedidos por telefone verificado via Supabase Auth OTP.
-- Nunca autorizar pela digitação de um número, perfil editável ou UUID do dispositivo.
create or replace function public.pitacco_customer_verified_phone_orders(p_slug text)
returns jsonb
language plpgsql stable security definer
set search_path to ''
as $$
declare
  sid uuid;
  normalized text;
  items jsonb;
begin
  if (select auth.uid()) is null then
    raise exception 'Confirme seu telefone por SMS para consultar pedidos'
      using errcode='42501';
  end if;

  select regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')
    into normalized
  from auth.users u
  where u.id=(select auth.uid()) and u.phone_confirmed_at is not null;
  if left(normalized,2)='55' and length(normalized) in (12,13) then
    normalized:=substr(normalized,3);
  end if;
  if normalized is null or normalized !~ '^[0-9]{10,11}$' then
    raise exception 'Telefone ainda não verificado' using errcode='42501';
  end if;

  select store_id into sid
  from public.public_menu_settings
  where slug=p_slug and enabled limit 1;
  if sid is null then
    raise exception 'Cardápio indisponível' using errcode='22023';
  end if;

  select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc),'[]'::jsonb)
    into items
  from (
    select
      o.id,
      public.pitacco_order_public_label(o.receipt,o.source) as number,
      o.created_at, o.status, o.gross as total,
      d.status as delivery_status,
      case when c.expires_at > now() then c.tracking_token else null end as tracking_token,
      case when d.source='proprio' and d.logistics_provider='loja'
              and d.status in ('atribuida','aceita','retirada')
        then pin.code else null end as delivery_code,
      coalesce((
        select jsonb_agg(jsonb_build_object(
          'name',left(it->>'name',160),'quantity',it->'quantity'
        ))
        from jsonb_array_elements(
          case when jsonb_typeof(o.receipt->'items')='array'
            then o.receipt->'items' else '[]'::jsonb end
        ) it
      ),'[]'::jsonb) as summary
    from public.orders o
    join lateral (
      select c.tracking_token,c.expires_at
      from public.public_checkouts c
      where c.store_id=o.store_id and c.order_id=o.id
        and regexp_replace(coalesce(c.phone,c.payload->>'phone',''),'[^0-9]','','g')
          in (normalized,'55'||normalized)
      order by c.created_at desc
      limit 1
    ) c on true
    left join public.deliveries d on d.store_id=o.store_id and d.order_id=o.id
    left join public.pitacco_own_delivery_codes pin
      on pin.store_id=o.store_id and pin.delivery_id=d.id
    where o.store_id=sid and o.source='proprio'
      and o.created_at>=now()-interval '180 days'
    order by o.created_at desc limit 50
  ) q;
  return jsonb_build_object('active',true,'orders',items);
end
$$;
revoke all on function public.pitacco_customer_verified_phone_orders(text)
  from public,anon,authenticated;
grant execute on function public.pitacco_customer_verified_phone_orders(text)
  to authenticated;

-- Códigos para gestores da loja, nunca retornados ao entregador.
-- Listagem limitada a entregas próprias ainda abertas.
create or replace function public.pitacco_merchant_active_delivery_codes(p_store uuid)
returns table(order_id uuid,code text)
language plpgsql stable security definer
set search_path to ''
as $$
begin
  if (select auth.uid()) is null or not public.is_store_manager(p_store) then
    raise exception 'Sem acesso a esta loja' using errcode='42501';
  end if;
  return query
  select o.id,pin.code
  from public.orders o
  join public.deliveries d on d.order_id=o.id and d.store_id=o.store_id
  join public.pitacco_own_delivery_codes pin
    on pin.delivery_id=d.id and pin.store_id=d.store_id
  where o.store_id=p_store and o.source='proprio'
    and d.source='proprio' and d.logistics_provider='loja'
    and d.status in ('atribuida','aceita','retirada')
    and o.status='accepted'
  order by o.created_at desc limit 100;
end
$$;
revoke all on function public.pitacco_merchant_active_delivery_codes(uuid)
  from public,anon,authenticated;
grant execute on function public.pitacco_merchant_active_delivery_codes(uuid)
  to authenticated;
