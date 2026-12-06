-- Tighten the existing audited no-PIN exception to digital-checkout orders only.
-- Requires 20261205213000 already applied; does not reapply previous migrations.
do $scope$
declare
 original text;
 needle constant text := 'if not found or purchase.source<>''proprio'' then'||E'\n    raise exception ''Esta entrega exige confirmação oficial da plataforma'' using errcode=''42501'';\n  end if;';
begin
 select pg_get_functiondef('public.pitacco_driver_complete_without_code(uuid)'::regprocedure)
 into original;
 if original is null or strpos(original,needle)=0 then
   raise exception 'No-code function changed; review before tightening its authorization';
 end if;
 if strpos(original,'public.public_checkouts checkout')>0 then
   raise exception 'Cardápio scope already installed; stop to avoid duplicate patch';
 end if;
 original:=replace(original,needle,
   needle||E'\n  -- Proof of a real checkout through the public digital menu, not POS/staff/manual orders.\n  if not exists (select 1 from public.public_checkouts checkout\n    where checkout.store_id=delivery.store_id and checkout.order_id=purchase.id\n      and checkout.tracking_token is not null) then\n    raise exception ''A opção sem código é exclusiva de pedidos do cardápio digital'' using errcode=''42501'';\n  end if;'
 );
 execute original;
end $scope$;

-- The client only receives eligibility for its own authorised delivery.
create or replace function public.pitacco_driver_cardapio_no_code_eligible(p_delivery uuid)
returns boolean language sql stable security definer set search_path=''
as $check$
 select (select auth.uid()) is not null
  and public.pitacco_courier_session_ready()
  and exists(
    select 1 from public.deliveries d
    join public.couriers c on c.id=d.courier_id and c.user_id=(select auth.uid())
      and c.active and (c.store_id=d.store_id or public.pitacco_courier_test_access(c.id,d.store_id))
    join public.orders o on o.id=d.order_id and o.store_id=d.store_id and o.source='proprio'
    join public.public_checkouts pc on pc.order_id=o.id and pc.store_id=o.store_id
      and pc.tracking_token is not null
    where d.id=p_delivery and d.source='proprio' and d.logistics_provider='loja'
      and d.status='retirada'
  );
$check$;
revoke all on function public.pitacco_driver_cardapio_no_code_eligible(uuid)
 from public,anon,authenticated;
grant execute on function public.pitacco_driver_cardapio_no_code_eligible(uuid)
 to authenticated;
