-- Staging only: quick cash counter sale with optional identification.
begin;
-- Derive the private anonymous variant from the canonical checkout; never accept
-- anonymous data in the public storefront. Keep the global rate cap, stock,
-- pricing, billing and validation. Defer auto-accept until the receipt is paid.
do $counter_checkout$
declare d text:=pg_get_functiondef('public.checkout_public_order(text,uuid,text,text,text,jsonb,text,text,text)'::regprocedure);
 a text:='FUNCTION public.checkout_public_order(';
 g text:='if length(v_phone) not between 10 and 13 then';
 r text:='or (select count(*) from public.public_checkouts c where c.store_id=cfg.store_id and c.phone=v_phone and c.created_at>now()-interval ''15 minutes'')>=5';
 p text:='perform pitacco_private.accept_own_from_checkout(oid,p_request)';
begin
 if strpos(d,a)=0 or strpos(d,g)=0 or strpos(d,r)=0 or strpos(d,p)=0 then raise exception 'Unexpected anonymous counter checkout anchor';end if;
 d:=replace(d,a,'FUNCTION pitacco_private.staff_counter_anonymous_checkout(');
 d:=replace(d,g,$g$if v_phone<>'' or p_customer is distinct from 'Venda de balcão' or p_fulfillment is distinct from 'pickup' or p_payment is distinct from 'dinheiro' or coalesce(p_address,'')<>'' or not exists(select 1 from public.public_menu_settings m where m.slug=p_slug and pitacco_private.staff_has_capability(m.store_id,'orders.create')) then$g$);
 d:=replace(d,r,'');
 d:=replace(d,p,'null');
 execute d;
end $counter_checkout$;
revoke all on function pitacco_private.staff_counter_anonymous_checkout(text,uuid,text,text,text,jsonb,text,text,text) from public,anon,authenticated,service_role;

-- The anonymous label is a receipt description, not a person or CRM profile.
do $counter_crm$
declare d text:=pg_get_functiondef('pitacco_private.merchant_customer_order_rows(uuid)'::regprocedure);
 a text:=$a$and x.name<>''$a$;
begin
 if strpos(d,a)=0 then raise exception 'Unexpected CRM anchor';end if;
 execute replace(d,a,a||$a$ and coalesce(o.receipt->>'no_customer','false')<>'true'$a$);
end $counter_crm$;

do $counter_receipt$
declare d text:=pg_get_functiondef('pitacco_private.staff_initial_cash_core(uuid,uuid,numeric,text,uuid)'::regprocedure);
begin
 if strpos(d,'FUNCTION pitacco_private.staff_initial_cash_core(')=0 or strpos(d,'''staff_cash_pickup_created''')=0 then raise exception 'Unexpected counter receipt guard';end if;
 execute replace(replace(d,'FUNCTION pitacco_private.staff_initial_cash_core(','FUNCTION pitacco_private.staff_counter_cash_core('),'''staff_cash_pickup_created''','''staff_cash_counter_created''');
end $counter_receipt$;
revoke all on function pitacco_private.staff_counter_cash_core(uuid,uuid,numeric,text,uuid) from public,anon,authenticated,service_role;

create or replace function public.pitacco_staff_create_cash_counter(p_store uuid,p_request uuid,p_items jsonb,p_customer text,p_phone text,p_notes text,p_no_customer boolean,p_expected_cents bigint)
returns uuid language plpgsql security definer set search_path='' as $staff_cart$
declare actor_id uuid:=auth.uid(); result jsonb; oid uuid; customer_value text:=btrim(coalesce(p_customer,'')); phone_value text:=pitacco_private.loyalty_normal_phone(p_phone); notes_value text:=btrim(coalesce(p_notes,'')); prior public.orders%rowtype; fingerprint text; amount numeric; slug_value text; p_timing constant text:='now'; entry jsonb; pid uuid; qty integer; opts jsonb; opt jsonb; item_count integer; total_qty integer:=0; normalized jsonb:='[]'::jsonb;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.create'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_no_customer is null or p_expected_cents is null or p_expected_cents not between 1 and 1000000 then raise exception 'Pagamento inválido' using errcode='22023';end if;
 if p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid
 or (p_no_customer and (customer_value<>'' or coalesce(btrim(p_phone),'')<>''))
 or (not p_no_customer and (char_length(customer_value) not between 2 and 120 or coalesce(phone_value,'') !~ '^[1-9][0-9](9[0-9]{8}|[2-9][0-9]{7})$'))
 or char_length(notes_value)>240 or jsonb_typeof(p_items) is distinct from 'array' or octet_length(p_items::text)>100000
 then raise exception 'Dados inválidos' using errcode='22023';end if;
 item_count:=jsonb_array_length(p_items);
 if item_count not between 1 and 20 then raise exception 'Quantidade de produtos inválida' using errcode='22023';end if;
 for entry in select value from jsonb_array_elements(p_items) loop
  if jsonb_typeof(entry) is distinct from 'object' then raise exception 'Item inválido' using errcode='22023';end if;
  if (entry-'product_id'-'quantity'-'options')<>'{}'::jsonb or jsonb_typeof(entry->'product_id') is distinct from 'string'
  or coalesce(entry->>'product_id','') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
  or jsonb_typeof(entry->'quantity') is distinct from 'number' or coalesce(entry->>'quantity','') !~ '^[0-9]{1,2}$'
  then raise exception 'Item inválido' using errcode='22023';end if;
  pid:=(entry->>'product_id')::uuid; qty:=(entry->>'quantity')::integer;
  opts:=coalesce(entry->'options','[]'::jsonb);
  if jsonb_typeof(opts) is distinct from 'array' then raise exception 'Complementos inválidos' using errcode='22023';end if;
  if jsonb_array_length(opts)>100 then raise exception 'Complementos inválidos' using errcode='22023';end if;
  for opt in select value from jsonb_array_elements(opts) loop
   if jsonb_typeof(opt) is distinct from 'string' or (opt#>>'{}') !~ '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$' then raise exception 'Complemento inválido' using errcode='22023';end if;
  end loop;
  if (select count(distinct (v#>>'{}')::uuid) from jsonb_array_elements(opts) v)<>jsonb_array_length(opts) then raise exception 'Complemento repetido' using errcode='22023';end if;
  select coalesce(jsonb_agg((v#>>'{}')::uuid order by (v#>>'{}')::uuid),'[]'::jsonb) into opts from jsonb_array_elements(opts) v;
  if qty not between 1 and 20 or exists(select 1 from jsonb_array_elements(normalized) e where (e->>'product_id')::uuid=pid and e->'options'=opts)
  then raise exception 'Quantidade inválida ou combinação repetida' using errcode='22023';end if;
  total_qty:=total_qty+qty;
  normalized:=normalized||jsonb_build_array(jsonb_build_object('product_id',pid,'quantity',qty,'options',opts));
 end loop;
 if total_qty>100 then raise exception 'Limite de unidades excedido' using errcode='22023';end if;
 select jsonb_agg(e order by e->>'product_id',e->'options') into normalized from jsonb_array_elements(normalized) e;
 fingerprint:=encode(sha256(convert_to(jsonb_build_array(normalized,customer_value,phone_value,notes_value,p_no_customer,p_expected_cents)::text,'UTF8')),'hex');
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text||p_request::text,0));
 select * into prior from public.orders where store_id=p_store and request_id=p_request;
 if found then
  if exists(select 1 from public.operation_audit a where a.store_id=p_store and a.order_id=prior.id and a.actor=actor_id and a.action='staff_cash_counter_created' and a.details->>'fingerprint'=fingerprint)
  then return prior.id;end if;
  raise exception 'Solicitação já utilizada' using errcode='42501';
 end if;
 if exists(select 1 from jsonb_array_elements(normalized) e where not exists(
  select 1 from public.products p where p.id=(e->>'product_id')::uuid and p.store_id=p_store and p.menu_active
  and not exists(select 1 from pitacco_private.pizza_catalog pc where pc.product_id=p.id)
  and not exists(select 1 from pitacco_private.combo_catalog cc where cc.product_id=p.id)))
 then raise exception 'Produto indisponível ou exige configuração especial' using errcode='42501';end if;
 -- Only sell available options from enabled groups of this specific product.
 for entry in select value from jsonb_array_elements(normalized) loop
  pid:=(entry->>'product_id')::uuid;
  if exists(select 1 from jsonb_array_elements_text(entry->'options') v where not exists(
    select 1 from public.product_options o join public.product_option_groups g on g.id=o.group_id
    where o.id=v::uuid and o.store_id=p_store and g.store_id=p_store and g.product_id=pid and g.enabled and o.available))
  then raise exception 'Complemento indisponível' using errcode='42501';end if;
  perform public.pitacco_validate_item_options(p_store,pid,entry->'options');
 end loop;
 if p_no_customer then
  select slug into slug_value from public.public_menu_settings where store_id=p_store and enabled;
  if slug_value is null then raise exception 'Cardápio indisponível';end if;
  result:=pitacco_private.staff_counter_anonymous_checkout(slug_value,p_request,'Venda de balcão','','',normalized,'pickup','dinheiro',notes_value);
 else
  result:=pitacco_private.staff_checkout_core(p_store,p_request,'balcao',customer_value,phone_value,'',normalized,'dinheiro',notes_value,'',null,null);
 end if;
 if result?'error' then raise exception 'Não foi possível registrar o pedido';end if;
 oid:=(result->>'order_id')::uuid;
 if oid is null or not exists(select 1 from public.orders where id=oid and store_id=p_store and request_id=p_request and source='proprio') then raise exception 'Pedido não confirmado';end if;
 select gross into strict amount from public.orders where id=oid and store_id=p_store for update;
 if round(amount*100)::bigint is distinct from p_expected_cents then raise exception 'Valor final alterado; confira o pagamento' using errcode='22023';end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(p_store,oid,actor_id,'staff_cash_counter_created',jsonb_build_object('fingerprint',fingerprint,'items',item_count,'units',total_qty,'timing',p_timing,'expected_cents',p_expected_cents,'no_customer',p_no_customer));

 perform pitacco_private.staff_counter_cash_core(oid,p_request,amount,'Pagamento presencial em dinheiro confirmado pelo atendente',p_store);
 update public.orders set receipt=receipt||jsonb_build_object('merchant_sale_mode','balcao','sales_channel','venda_direta','point_of_sale',true,'no_customer',p_no_customer,'payment_status','paid','payment_confirmed',true,'payment_channel','presencial','staff_payment_timing','now') where id=oid and store_id=p_store;
 if p_no_customer then
  if exists(select 1 from public.acceptance_settings a where a.store_id=p_store and a.source='proprio' and a.mode='automatic' and a.enabled) then
   perform pitacco_private.accept_own_from_checkout(oid,p_request);
  end if;
 end if;
 return oid;
end $staff_cart$;

revoke all on function public.pitacco_staff_create_cash_counter(uuid,uuid,jsonb,text,text,text,boolean,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_staff_create_cash_counter(uuid,uuid,jsonb,text,text,text,boolean,bigint) to authenticated;
notify pgrst,'reload schema';
commit;
