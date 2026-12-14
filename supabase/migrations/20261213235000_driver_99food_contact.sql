-- Extend only the existing authenticated active-delivery contact RPC.
-- Never expose receipt contents or phone numbers on the common delivery list.
begin;
do $patch$
declare f text;
 phone_anchor text:=$a$    nullif(v_checkout_phone,'')$a$;
 phone_replacement text:=$a$    case when v_delivery.source='99food' then nullif(v_receipt->>'customer_virtual_phone','') end,
    nullif(v_checkout_phone,'')$a$;
 locator_anchor text:=$a$    nullif(v_receipt->>'localizer','')$a$;
 locator_replacement text:=$a$    case when v_delivery.source='99food' and v_phone=nullif(pg_catalog.btrim(v_receipt->>'customer_virtual_phone'),'') then nullif(v_receipt->>'customer_locator','') end,
    nullif(v_receipt->>'localizer','')$a$;
 kind_anchor text:=$a$  if v_digits ~ '^0(800|300|303|900)[0-9]+$' then$a$;
 kind_replacement text:=$a$  if v_delivery.source='99food' and v_phone=nullif(pg_catalog.btrim(v_receipt->>'customer_virtual_phone'),'')
     and v_digits !~ '^(55)?0(800|300|303|900)[0-9]+$' then
    v_kind := 'virtual';
  elsif v_digits ~ '^0(800|300|303|900)[0-9]+$' then$a$;
begin
 select pg_get_functiondef('public.pitacco_driver_order_detail(uuid)'::regprocedure) into f;
 if strpos(f,'customer_virtual_phone')>0 then raise exception 'Existing 99Food contact handling needs review'; end if;
 if strpos(f,phone_anchor)=0 or strpos(f,locator_anchor)=0 or strpos(f,kind_anchor)=0
 or strpos(f,'pitacco_courier_session_ready()')=0 or strpos(f,'c.user_id = (select auth.uid())')=0
 or strpos(f,'d.status not in (''entregue'',''cancelada'')')=0
 or strpos(f,'d.logistics_provider = ''loja''')=0 then raise exception 'Unexpected order detail RPC; unchanged';end if;
 execute replace(replace(replace(f,phone_anchor,phone_replacement),locator_anchor,locator_replacement),kind_anchor,kind_replacement);
end $patch$;
revoke all on function public.pitacco_driver_order_detail(uuid) from public,anon;
grant execute on function public.pitacco_driver_order_detail(uuid) to authenticated;
commit;
