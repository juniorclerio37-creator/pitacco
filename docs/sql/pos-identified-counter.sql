-- Staging: named counter sales, same configured payment and receipt path.
begin;
do $named$
declare d text; a text;
begin
 d:=pg_get_functiondef('pitacco_private.staff_counter_external_checkout(text,uuid,text,text,text,jsonb,text,text,text)'::regprocedure);
 a:=$a$v_phone<>'' or p_customer is distinct from 'Venda de balcão'$a$;
 if strpos(d,a)=0 then raise exception 'Named counter identity anchor missing';end if;
 execute replace(replace(d,'FUNCTION pitacco_private.staff_counter_external_checkout(','FUNCTION pitacco_private.pos_named_counter_checkout('),a,$a$v_phone !~ '^[1-9][0-9](9[0-9]{8}|[2-9][0-9]{7})$' or char_length(btrim(coalesce(p_customer,''))) not between 2 and 120$a$);
 d:=pg_get_functiondef('public.pitacco_loyalty_checkout(text,uuid,text,text,text,jsonb,text,text,text,text,text,text,uuid,timestamptz,text)'::regprocedure);
 a:='result:=public.checkout_public_order(p_slug,p_request,p_customer,p_phone,p_address,p_items,p_fulfillment,p_payment,p_notes);';
 if strpos(d,a)=0 then raise exception 'Named counter loyalty checkout anchor missing';end if;
 execute replace(replace(d,'FUNCTION public.pitacco_loyalty_checkout(','FUNCTION pitacco_private.pos_named_counter_loyalty('),a,'result:=pitacco_private.pos_named_counter_checkout(p_slug,p_request,p_customer,p_phone,p_address,p_items,p_fulfillment,p_payment,p_notes);');
end $named$;
create or replace function pitacco_private.pos_named_counter_write(p_store uuid,p_request uuid,p_items jsonb,p_notes text,p_payment text,p_expected_cents bigint,p_price_revision bigint,p_customer text,p_phone text)
returns uuid language plpgsql security definer set search_path='' as $staff_cart$
declare customer_value text:=btrim(coalesce(p_customer,'')); phone_value text:=pitacco_private.loyalty_normal_phone(p_phone); actor_id uuid:=auth.uid(); result jsonb; oid uuid; notes_value text:=btrim(coalesce(p_notes,'')); prior public.orders%rowtype; fingerprint text; amount numeric; slug_value text; p_timing constant text:='now'; entry jsonb; pid uuid; qty integer; opts jsonb; opt jsonb; item_count integer; total_qty integer:=0; normalized jsonb:='[]'::jsonb;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.pos_can_create(p_store),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if char_length(customer_value) not between 2 and 120 or coalesce(phone_value,'') !~ '^[1-9][0-9](9[0-9]{8}|[2-9][0-9]{7})$' then raise exception 'Informe nome e telefone com DDD' using errcode='22023';end if;
 if p_payment is null or p_payment not in ('dinheiro','cartao_credito','cartao_debito','pix_manual','pix_maquininha','voucher_alelo','voucher_pluxee','voucher_vr','voucher_ticket') or p_price_revision is null or p_price_revision<0 or p_expected_cents is null or p_expected_cents not between 1 and 1000000 then raise exception 'Pagamento inválido' using errcode='22023';end if;
 if p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid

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
 fingerprint:=encode(sha256(convert_to(jsonb_build_array(normalized,customer_value,phone_value,notes_value,p_payment,p_expected_cents,p_price_revision)::text,'UTF8')),'hex');
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text||p_request::text,0));
 select * into prior from public.orders where store_id=p_store and request_id=p_request;
 if found then
  if exists(select 1 from public.operation_audit a where a.store_id=p_store and a.order_id=prior.id and a.actor=actor_id and a.action='staff_external_counter_created' and a.details->>'fingerprint'=fingerprint)
  then return prior.id;end if;
  raise exception 'Solicitação já utilizada' using errcode='42501';
 end if;
 if exists(select 1 from jsonb_array_elements(normalized) e where not exists(
  select 1 from public.products p where p.id=(e->>'product_id')::uuid and p.store_id=p_store and p.menu_active
))
 then raise exception 'Produto indisponível ou exige configuração especial' using errcode='42501';end if;
 -- Only sell available options from enabled groups of this specific product.
 for entry in select value from jsonb_array_elements(normalized) loop
  pid:=(entry->>'product_id')::uuid;

  perform public.pitacco_validate_item_options(p_store,pid,entry->'options');
 end loop;
 select slug into slug_value from public.public_menu_settings where store_id=p_store and enabled;
 if slug_value is null then raise exception 'Cardápio indisponível';end if;
 if pitacco_private.loyalty_available(p_store) then
  result:=pitacco_private.pos_named_counter_loyalty(slug_value,p_request,customer_value,phone_value,'',normalized,'pickup',p_payment,notes_value,'','','',null,null,null);
 else
  result:=pitacco_private.pos_named_counter_checkout(slug_value,p_request,customer_value,phone_value,'',normalized,'pickup',p_payment,notes_value);
 end if;
 if result?'error' then raise exception 'Não foi possível registrar o pedido';end if;
 oid:=(result->>'order_id')::uuid;
 if oid is null or not exists(select 1 from public.orders where id=oid and store_id=p_store and request_id=p_request and source='proprio') then raise exception 'Pedido não confirmado';end if;
 select gross into strict amount from public.orders where id=oid and store_id=p_store for update;
 if round(amount*100)::bigint is distinct from p_expected_cents or (select coalesce((receipt->'payment_price'->>'revision')::bigint,0) from public.orders where id=oid) is distinct from p_price_revision then raise exception 'Valor final alterado; confira o pagamento' using errcode='22023';end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(p_store,oid,actor_id,'staff_external_counter_created',jsonb_build_object('fingerprint',fingerprint,'items',item_count,'units',total_qty,'timing',p_timing,'expected_cents',p_expected_cents,'no_customer',false,'method',p_payment,'price_revision',p_price_revision));

 perform pitacco_private.staff_counter_external_receipt(oid,p_request,amount,'Pagamento presencial confirmado pelo atendente',p_store);
 update public.orders set receipt=receipt||jsonb_build_object('merchant_sale_mode','balcao','sales_channel','venda_direta','point_of_sale',true,'no_customer',false,'payment_status','paid','payment_confirmed',true,'payment_channel','presencial','staff_payment_timing','now') where id=oid and store_id=p_store;
 if exists(select 1 from public.acceptance_settings a where a.store_id=p_store and a.source='proprio' and a.mode='automatic' and a.enabled) then
  perform pitacco_private.accept_own_from_checkout(oid,p_request);
 end if;
 return oid;
end $staff_cart$;


revoke all on function pitacco_private.pos_named_counter_checkout(text,uuid,text,text,text,jsonb,text,text,text),pitacco_private.pos_named_counter_loyalty(text,uuid,text,text,text,jsonb,text,text,text,text,text,text,uuid,timestamptz,text),pitacco_private.pos_named_counter_write(uuid,uuid,jsonb,text,text,bigint,bigint,text,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_pos_identified_counter(p_store uuid,p_request uuid,p_items jsonb,p_notes text,p_payment text,p_expected_cents bigint,p_price_revision bigint,p_customer text,p_phone text)
returns jsonb language plpgsql security definer set search_path='' as $pos$
declare oid uuid;
begin
 if not pitacco_private.pos_can_create(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 oid:=pitacco_private.pos_named_counter_write(p_store,p_request,p_items,p_notes,p_payment,p_expected_cents,p_price_revision,p_customer,p_phone);
 return jsonb_build_object('order_id',oid,'total',p_expected_cents::numeric/100,'payment_status','paid');
end $pos$;
revoke all on function public.pitacco_pos_identified_counter(uuid,uuid,jsonb,text,text,bigint,bigint,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_pos_identified_counter(uuid,uuid,jsonb,text,text,bigint,bigint,text,text) to authenticated;
notify pgrst,'reload schema';
commit;
