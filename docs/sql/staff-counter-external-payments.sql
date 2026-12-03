-- Staging only: configured external payments for anonymous counter sales.
begin;
create or replace function pitacco_private.staff_counter_method_allowed(p_store uuid,p_request uuid,p_method text,p_public text[],p_pdv text[])
returns boolean language sql stable set search_path='' as $allowed$
 select coalesce(pitacco_private.staff_has_capability(p_store,'orders.create') and p_method in ('dinheiro','cartao_credito','cartao_debito','pix_manual','pix_maquininha','voucher_alelo','voucher_pluxee','voucher_vr','voucher_ticket')
 and (p_method=any(coalesce(p_pdv,p_public)) or (p_method in ('cartao_credito','cartao_debito') and 'cartao_entrega'=any(coalesce(p_pdv,p_public)))),false);
$allowed$;
revoke all on function pitacco_private.staff_counter_method_allowed(uuid,uuid,text,text[],text[]) from public,anon,authenticated,service_role;
create or replace function public.pitacco_staff_counter_payment_options(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $options$
declare cfg public.public_menu_settings%rowtype; result jsonb;
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.create'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into cfg from public.public_menu_settings where store_id=p_store and enabled;
 if not found then return '[]'::jsonb;end if;
 select coalesce(jsonb_agg(jsonb_build_object('method',m.method,'adjustment_bps',coalesce(d.active_adjustment_bps,0),'revision',case when coalesce(d.active_adjustment_bps,0)<>0 then d.active_revision else 0 end) order by m.pos),'[]'::jsonb)
 into result from unnest(array['dinheiro','cartao_credito','cartao_debito','pix_manual','pix_maquininha','voucher_alelo','voucher_pluxee','voucher_vr','voucher_ticket']::text[]) with ordinality m(method,pos)
 left join pitacco_private.payment_pricing_drafts d on d.store_id=p_store and d.channel='balcao' and d.method=m.method
 where pitacco_private.staff_counter_method_allowed(p_store,null,m.method,cfg.payment_methods,cfg.pdv_payment_methods);
 return result;
end $options$;
revoke all on function public.pitacco_staff_counter_payment_options(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_staff_counter_payment_options(uuid) to authenticated;
create or replace function pitacco_private.staff_counter_payment_price(p_store uuid,p_request uuid,p_method text,p_subtotal numeric,p_discount numeric,p_fee numeric)
returns jsonb language plpgsql stable set search_path='' as $price$
declare rate integer; rev bigint;
begin
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.create'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select active_adjustment_bps,active_revision into rate,rev from pitacco_private.payment_pricing_drafts where store_id=p_store and channel='balcao' and method=p_method;
 if coalesce(rate,0)=0 then return null;end if;
 return pitacco_private.payment_price_breakdown(round(p_subtotal*100)::bigint,round(p_discount*100)::bigint,round(p_fee*100)::bigint,p_method,rate,0)||jsonb_build_object('revision',rev,'channel','balcao','method',p_method);
end $price$;
revoke all on function pitacco_private.staff_counter_payment_price(uuid,uuid,text,numeric,numeric,numeric) from public,anon,authenticated,service_role;
do $external_checkout$
declare d text:=pg_get_functiondef('pitacco_private.staff_counter_anonymous_checkout(text,uuid,text,text,text,jsonb,text,text,text)'::regprocedure);
 a text:='FUNCTION pitacco_private.staff_counter_anonymous_checkout(';
 g text:=$g$p_payment is distinct from 'dinheiro'$g$;
 m text:='pitacco_private.checkout_channel_payment_allowed(';
 p text:='pitacco_private.checkout_payment_price(';
begin
 if strpos(d,a)=0 or strpos(d,g)=0 or strpos(d,m)=0 or strpos(d,p)=0 then raise exception 'Unexpected counter payment anchors';end if;
 d:=replace(d,a,'FUNCTION pitacco_private.staff_counter_external_checkout(');
 d:=replace(d,g,$g$(p_payment is null or p_payment not in ('dinheiro','cartao_credito','cartao_debito','pix_manual','pix_maquininha','voucher_alelo','voucher_pluxee','voucher_vr','voucher_ticket'))$g$);
 d:=replace(d,m,'pitacco_private.staff_counter_method_allowed(');
 d:=replace(d,p,'pitacco_private.staff_counter_payment_price(');
 execute d;
end $external_checkout$;
revoke all on function pitacco_private.staff_counter_external_checkout(text,uuid,text,text,text,jsonb,text,text,text) from public,anon,authenticated,service_role;
do $external_receipt$
declare d text:=pg_get_functiondef('pitacco_private.staff_counter_cash_core(uuid,uuid,numeric,text,uuid)'::regprocedure);
 a text:='FUNCTION pitacco_private.staff_counter_cash_core(';
 g text:=$g$o.receipt->>'payment' is distinct from 'dinheiro'$g$;
begin
 if strpos(d,a)=0 or strpos(d,g)=0 or strpos(d,'''staff_cash_counter_created''')=0 then raise exception 'Unexpected counter receipt anchors';end if;
 d:=replace(d,a,'FUNCTION pitacco_private.staff_counter_external_receipt(');
 d:=replace(d,g,$g$coalesce(o.receipt->>'payment','') not in ('dinheiro','cartao_credito','cartao_debito','pix_manual','pix_maquininha','voucher_alelo','voucher_pluxee','voucher_vr','voucher_ticket')$g$);
 d:=replace(d,'''staff_cash_counter_created''','''staff_external_counter_created''');
 execute d;
end $external_receipt$;
revoke all on function pitacco_private.staff_counter_external_receipt(uuid,uuid,numeric,text,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_staff_create_anonymous_counter(p_store uuid,p_request uuid,p_items jsonb,p_notes text,p_payment text,p_expected_cents bigint,p_price_revision bigint)
returns uuid language plpgsql security definer set search_path='' as $staff_cart$
declare actor_id uuid:=auth.uid(); result jsonb; oid uuid; notes_value text:=btrim(coalesce(p_notes,'')); prior public.orders%rowtype; fingerprint text; amount numeric; slug_value text; p_timing constant text:='now'; entry jsonb; pid uuid; qty integer; opts jsonb; opt jsonb; item_count integer; total_qty integer:=0; normalized jsonb:='[]'::jsonb;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.create'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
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
 fingerprint:=encode(sha256(convert_to(jsonb_build_array(normalized,notes_value,p_payment,p_expected_cents,p_price_revision)::text,'UTF8')),'hex');
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text||p_request::text,0));
 select * into prior from public.orders where store_id=p_store and request_id=p_request;
 if found then
  if exists(select 1 from public.operation_audit a where a.store_id=p_store and a.order_id=prior.id and a.actor=actor_id and a.action='staff_external_counter_created' and a.details->>'fingerprint'=fingerprint)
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
 select slug into slug_value from public.public_menu_settings where store_id=p_store and enabled;
 if slug_value is null then raise exception 'Cardápio indisponível';end if;
 result:=pitacco_private.staff_counter_external_checkout(slug_value,p_request,'Venda de balcão','','',normalized,'pickup',p_payment,notes_value);
 if result?'error' then raise exception 'Não foi possível registrar o pedido';end if;
 oid:=(result->>'order_id')::uuid;
 if oid is null or not exists(select 1 from public.orders where id=oid and store_id=p_store and request_id=p_request and source='proprio') then raise exception 'Pedido não confirmado';end if;
 select gross into strict amount from public.orders where id=oid and store_id=p_store for update;
 if round(amount*100)::bigint is distinct from p_expected_cents or (select coalesce((receipt->'payment_price'->>'revision')::bigint,0) from public.orders where id=oid) is distinct from p_price_revision then raise exception 'Valor final alterado; confira o pagamento' using errcode='22023';end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(p_store,oid,actor_id,'staff_external_counter_created',jsonb_build_object('fingerprint',fingerprint,'items',item_count,'units',total_qty,'timing',p_timing,'expected_cents',p_expected_cents,'no_customer',true,'method',p_payment,'price_revision',p_price_revision));

 perform pitacco_private.staff_counter_external_receipt(oid,p_request,amount,'Pagamento presencial confirmado pelo atendente',p_store);
 update public.orders set receipt=receipt||jsonb_build_object('merchant_sale_mode','balcao','sales_channel','venda_direta','point_of_sale',true,'no_customer',true,'payment_status','paid','payment_confirmed',true,'payment_channel','presencial','staff_payment_timing','now') where id=oid and store_id=p_store;
 if exists(select 1 from public.acceptance_settings a where a.store_id=p_store and a.source='proprio' and a.mode='automatic' and a.enabled) then
  perform pitacco_private.accept_own_from_checkout(oid,p_request);
 end if;
 return oid;
end $staff_cart$;

revoke all on function public.pitacco_staff_create_anonymous_counter(uuid,uuid,jsonb,text,text,bigint,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_staff_create_anonymous_counter(uuid,uuid,jsonb,text,text,bigint,bigint) to authenticated;
notify pgrst,'reload schema';
commit;
