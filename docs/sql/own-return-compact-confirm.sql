-- Compact manager return receipt: original sale prices, not current catalog prices.
-- Installation does not update any existing orders, balances or return records.
begin;
alter table pitacco_private.own_delivery_returns add column if not exists received_name text;
create or replace function pitacco_private.own_return_price_cents(p_value text)
returns bigint language sql immutable set search_path='' as $f$
 select case when p_value ~ '^[0-9]{1,7}([.][0-9]{1,2}0*)?$' then
  case when p_value::numeric between 0 and 1000000 then round(p_value::numeric*100)::bigint end end
$f$;
revoke all on function pitacco_private.own_return_price_cents(text) from public,anon,authenticated,service_role;

-- The canonical checkout snapshots unit_total inclusive of selected modifiers.
-- Older records may use unit_price and priced modifiers: accept this fallback
-- only if the entire reconstructed subtotal reconciles to the saved subtotal.
create or replace function pitacco_private.own_return_price_lines(p_receipt jsonb)
returns jsonb language plpgsql immutable set search_path='' as $f$
declare x jsonb;m jsonb;n int:=0;j jsonb:='[]';u bigint;base bigint;extra bigint;mp bigint;qty int;mq int;all_known boolean:=true;fallback boolean;sum_cents numeric:=0;subtotal bigint;valid_mods boolean;
begin
 if jsonb_typeof(p_receipt->'items') is distinct from 'array' or jsonb_array_length(p_receipt->'items')>100 then return '[]';end if;
 for x in select value from jsonb_array_elements(p_receipt->'items') loop
  n:=n+1;u:=null;fallback:=false;
  if coalesce(x->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then return '[]';end if;
  qty:=(x->>'quantity')::int;
  if x ? 'unit_total' then u:=pitacco_private.own_return_price_cents(x->>'unit_total');
  else
   fallback:=true;base:=pitacco_private.own_return_price_cents(x->>'unit_price');extra:=0;valid_mods:=true;
   if x ? 'modifiers' and jsonb_typeof(x->'modifiers') is distinct from 'array' then valid_mods:=false;
   elsif x ? 'options' and coalesce(x->'options','[]'::jsonb)<>'[]'::jsonb and not(x ? 'modifiers') then valid_mods:=false;
   else
    for m in select value from jsonb_array_elements(coalesce(x->'modifiers','[]'::jsonb)) loop
     mp:=pitacco_private.own_return_price_cents(coalesce(m->>'unit_price',m->>'price',m->>'additional_price'));
     if jsonb_typeof(m) is distinct from 'object' or mp is null or coalesce(m->>'quantity','1') !~ '^[1-9][0-9]{0,2}$' then valid_mods:=false;exit;end if;
     mq:=coalesce(m->>'quantity','1')::int;extra:=extra+mp*mq;
    end loop;
   end if;
   if valid_mods and base is not null and base+extra<=100000000 then u:=base+extra;end if;
  end if;
  if u is null then all_known:=false;else sum_cents:=sum_cents+u*qty;end if;
  j:=j||jsonb_build_array(jsonb_build_object('line',n,'name',left(x->>'name',150),'quantity',qty,'unit_cents',u,'fallback',fallback));
 end loop;
 subtotal:=pitacco_private.own_return_price_cents(p_receipt->>'subtotal');
 if not all_known or subtotal is null or subtotal<>sum_cents then
  select coalesce(jsonb_agg(case when (v->>'fallback')::boolean then jsonb_set(v,'{unit_cents}','null'::jsonb) else v end order by (v->>'line')::int),'[]') into j from jsonb_array_elements(j) v;
 end if;
 return j;
end $f$;
revoke all on function pitacco_private.own_return_price_lines(jsonb) from public,anon,authenticated,service_role;

create or replace function pitacco_private.own_return_line_details(p_delivery uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;receipt jsonb;prices jsonb;i jsonb;x jsonb;v jsonb;photo text;pid text;matches int;j jsonb:='[]';
begin
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery;
 if not found then return '[]';end if;
 select o.receipt into receipt from public.orders o where o.id=r.order_id and o.store_id=r.store_id;
 prices:=pitacco_private.own_return_price_lines(receipt);
 for i in select value from jsonb_array_elements(r.items) loop
  x:=receipt->'items'->((i->>'line')::int-1);
  select value into v from jsonb_array_elements(prices) where value->>'line'=i->>'line' and value->>'name'=i->>'name' and value->>'quantity'=i->>'quantity';
  photo:=null;pid:=null;
  if left(x->>'name',150)=i->>'name' and x->>'quantity'=i->>'quantity' then
   photo:=coalesce(nullif(x->>'image_url',''),nullif(x->>'photo_url',''),nullif(x->>'image',''));
   pid:=x->>'product_id';
  end if;
  if photo is null then
   select count(*),min(coalesce(nullif(to_jsonb(p)->>'image_url',''),nullif(to_jsonb(p)->>'photo_url',''),nullif(to_jsonb(p)->>'image','')))
   into matches,photo from public.products p where p.store_id=r.store_id and
    (case when pid ~ '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$' then p.id::text=pid else lower(trim(p.name))=lower(trim(i->>'name')) end);
   if matches<>1 then photo:=null;end if;
  end if;
  if photo is not null and (length(photo)>2048 or photo !~ '^https://') then photo:=null;end if;
  j:=j||jsonb_build_array(i||jsonb_build_object('unit_cents',v->'unit_cents','photo_url',photo));
 end loop;
 return j;
end $f$;
revoke all on function pitacco_private.own_return_line_details(uuid) from public,anon,authenticated,service_role;

create or replace function public.pitacco_own_return_inspection_details(p_delivery uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;
begin
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery;
 if auth.uid() is null or not found or not coalesce(public.is_store_manager(r.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object('items',pitacco_private.own_return_line_details(p_delivery),'received_name',r.received_name);
end $f$;
revoke all on function public.pitacco_own_return_inspection_details(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_inspection_details(uuid) to authenticated;

-- The manager's explicit declaration is audited, not a fabricated finding.
-- This compact path supports the existing agreement-and-proven-fault basis.
-- Existing detailed review/reversal functions and ledger permissions remain.
create or replace function public.pitacco_own_return_confirm_compact(p_delivery uuid,p_inspection jsonb,p_received_name text,p_discount boolean,p_authorized boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;a uuid:=auth.uid();nm text:=btrim(coalesce(p_received_name,''));i jsonb;x jsonb;qty bigint;u bigint;cents bigint:=0;j jsonb;old_name text;decl text;
begin
 if a is null or length(nm) not between 2 and 120 or p_discount is null then raise exception 'Informe o nome de quem recebeu a devolução' using errcode='22023';end if;
 -- The original RPC checks manager scope, custody and item counts and locks
 -- order, delivery and return in their existing canonical order.
 perform public.pitacco_own_return_action(p_delivery,'receive',null,p_inspection);
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery for update;
 if not found or not coalesce(public.is_store_manager(r.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 old_name:=r.received_name;
 if old_name is not null and old_name<>nm then raise exception 'Recebimento já registrado com outro nome' using errcode='55000';end if;
 if p_discount then
  if p_authorized is distinct from true then raise exception 'Desconto exige autorização e responsabilidade comprovadas' using errcode='22023';end if;
  for i in select value from jsonb_array_elements(pitacco_private.own_return_line_details(p_delivery)) loop
   select value into x from jsonb_array_elements(p_inspection) where value->>'line'=i->>'line';
   qty:=(x->>'damaged')::int+(x->>'missing')::int;
   if qty>0 then
    u:=(i->>'unit_cents')::bigint;
    if u is null then raise exception 'Preço original indisponível para um item; não é possível lançar desconto automático' using errcode='22023';end if;
    cents:=cents+qty*u;
   end if;
  end loop;
  if cents<=0 or cents>100000000 then raise exception 'Valor de desconto inválido' using errcode='22023';end if;
  decl:='Declaração da loja: acordo prévio aplicável, culpa exclusiva comprovada, entregador ouvido e documentação mantida. Recebido por: '||nm;
  j:=public.pitacco_own_return_confirm(p_delivery,p_inspection,'approved_pending_posting',cents,cents,decl,true,true,'agreement_and_proven_fault','Declaração registrada na conferência '||p_delivery::text||' / '||nm);
  if j->>'posted' is distinct from 'true' then raise exception 'Desconto não lançado; verifique a elegibilidade do pedido' using errcode='55000';end if;
 else
  j:=public.pitacco_own_return_confirm(p_delivery,p_inspection,'waived');
 end if;
 if old_name is null then
  update pitacco_private.own_delivery_returns set received_name=nm where delivery_id=p_delivery;
  insert into public.operation_audit(store_id,order_id,actor,action,details) values(r.store_id,r.order_id,a,'own_return_received_name',jsonb_build_object('delivery',p_delivery,'received_name',nm,'discount_requested',p_discount,'declared_authorized',p_discount and p_authorized,'cents',cents));
 end if;
 return j||jsonb_build_object('received_name',nm);
end $f$;
revoke all on function public.pitacco_own_return_confirm_compact(uuid,jsonb,text,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_confirm_compact(uuid,jsonb,text,boolean,boolean) to authenticated;
-- The name is visible in historical manager details, never exposed to couriers.
do $patch$
declare f text;anchor text:=$a$'delivery_id',r.delivery_id,'order_id',r.order_id$a$;
begin
 select pg_get_functiondef('public.pitacco_own_return_list(uuid)'::regprocedure) into f;
 if strpos(f,'''received_name''')=0 then
  if strpos(f,anchor)=0 or strpos(f,'pitacco_courier_session_ready()')=0 then raise exception 'Unexpected return list definition';end if;
  execute replace(f,anchor,anchor||$a$,'received_name',case when p_store is not null then r.received_name end$a$);
 end if;
end $patch$;

commit;
