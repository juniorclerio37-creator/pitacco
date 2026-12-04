-- Staged after integration-hub-partner-order-cards.sql. Only a generic
-- occurrence is exposed, using the existing expiring customer tracking token.
-- No provider details, identifiers, return codes, fees or refund promises.
begin;
create or replace function pitacco_private.public_partner_delivery_notice(p_store uuid,p_order uuid)
returns text language sql stable set search_path='' as $f$
 select 'delivery_issue'::text
 from pitacco_private.integration_partner_order_card c
 join public.orders o on o.id=c.order_id and o.store_id=c.store_id
 where c.store_id=p_store and c.order_id=p_order and o.source='proprio'
 and o.status='accepted'
 and coalesce(o.receipt->>'logistics','')<>'retirada'
 and coalesce(o.receipt->>'address','')<>'retirada'
 and c.state='attention'
 and c.occurrence in ('delivery_issue','return_checking','return_in_progress','return_reported')
 and c.verified_at<=now()
 -- An unresolved occurrence is not a live location or ETA. Keep the neutral
 -- notice until the trusted projection is superseded or the order is closed.
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.logistics_provider='loja' and d.courier_id is not null and d.status not in ('cancelada','entregue'))
 limit 1
$f$;
revoke all on function pitacco_private.public_partner_delivery_notice(uuid,uuid) from public,anon,authenticated,service_role;
do $patch$
declare f text;anchor text:='''payment_method'', o.receipt ->> ''payment''::text';replacement text;
begin
 select pg_get_functiondef('public.pitacco_track_public_order(uuid)'::regprocedure) into f;
 if f is null then raise exception 'Tracking function missing';end if;
 if strpos(f,'pitacco_private.public_partner_delivery_notice(')>0 then return;end if;
 -- pg_get_functiondef may retain the original source spacing.
 anchor:='''payment_method'',o.receipt->>''payment''';
 if strpos(f,anchor)=0 then anchor:='''payment_method'', o.receipt ->> ''payment''::text';end if;
 if strpos(f,anchor)=0 then raise exception 'Tracking notice anchor missing';end if;
 replacement:=anchor||',''partner_delivery_notice'',case when coalesce(c.payload->>''fulfillment'','''')<>''pickup'' then pitacco_private.public_partner_delivery_notice(o.store_id,o.id) end';
 execute replace(f,anchor,replacement);
end $patch$;
commit;
