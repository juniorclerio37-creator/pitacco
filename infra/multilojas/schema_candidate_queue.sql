create or replace function pitacco_private.courier_queue_channel_eligible(p_delivery uuid)
returns boolean language plpgsql stable security invoker set search_path='' as $f$
declare d public.deliveries%rowtype; o public.orders%rowtype; allowed boolean;
begin
 select * into d from public.deliveries where id=p_delivery;
 if not found or d.logistics_provider is distinct from 'loja' or coalesce(d.external_delivery_status,'')<>'' then return false;end if;
 select * into o from public.orders where id=d.order_id and store_id=d.store_id;
 if not found or o.source is distinct from d.source or o.status is distinct from 'accepted'
 or o.preparation_status is distinct from 'ready' then return false;end if;
 if o.source='proprio' then return coalesce(o.receipt->>'logistics','')<>'retirada';end if;
 if o.receipt->>'logistics' is distinct from 'loja' then return false;end if;
 if o.source='ifood' then
  if o.receipt->>'ifood_status' is distinct from 'READY_TO_PICKUP'
  or coalesce(o.receipt->>'ifood_manual_cancel','') in ('requested','pending')
  or coalesce(o.receipt->>'ifood_shipping_state','') not in ('','cancelled','canceled')
  or to_regclass('pitacco_private.ifood_courier_dispatch') is null
  or to_regclass('pitacco_private.ifood_order_links') is null
  or to_regclass('pitacco_private.ifood_merchants') is null then return false;end if;
  select exists(select 1 from pitacco_private.ifood_order_links l join pitacco_private.ifood_merchants m
   on m.merchant_id=l.merchant_id and m.store_id=d.store_id and m.enabled where l.order_id=o.id)
   and not exists(select 1 from pitacco_private.ifood_courier_dispatch j where j.delivery_id=d.id)
   into allowed;
  return allowed is true;
 end if;
 -- 99Food provider status 400 can be returned by Ready itself. Do not infer
 -- physical departure or assume a provider-side courier can be changed.
 -- Production enablement is a separate reviewed, per-store operation.
 if o.source='99food' then
  if not exists(select 1 from pitacco_private.courier_queue_marketplace_gates g
   where g.store_id=d.store_id and g.source='99food' and g.enabled) then return false;end if;
  if o.receipt?'marketplace_connection_id' and not exists(
   select 1 from pitacco_private.marketplace_99food_own_gate_v2(o.id)
  ) then return false;end if;
  if o.receipt->>'environment' is distinct from 'production' or o.receipt->'is_test' is distinct from 'false'::jsonb
  or o.receipt->'test' is distinct from 'false'::jsonb or o.receipt->'provider_sandbox' is distinct from 'false'::jsonb
  or o.receipt->'provider_status' not in ('200'::jsonb,'400'::jsonb)
  or o.receipt->'provider_status' is null
  or o.receipt ? 'provider_dispatch_confirmed_at'
  or to_regclass('pitacco_private.food99_production_admissions') is null
  or to_regclass('pitacco_private.food99_production_actions') is null
  or to_regclass('pitacco_private.food99_production_own_journal') is null then return false;end if;
  select exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id
   and a.store_id=d.store_id and a.provider_order_id=o.receipt->>'external_order_id')
   and exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id and j.store_id=d.store_id
    and j.action='ready' and j.state='committed' and j.provider_errno=0
    and to_jsonb(j.provider_status)=o.receipt->'provider_status')
   and not exists(select 1 from pitacco_private.food99_production_actions j where j.order_id=o.id
    and (j.state<>'committed' or j.action='cancel'))
   and not exists(select 1 from pitacco_private.food99_production_own_journal j where j.order_id=o.id)
   into allowed;
  return allowed is true;
 end if;
 return false;
end $f$;
revoke all on function pitacco_private.courier_queue_channel_eligible(uuid) from public,anon,authenticated,service_role;
