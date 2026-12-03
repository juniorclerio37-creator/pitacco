-- Staging only: atomic launch of a real kitchen order into an open local-service tab.
begin;
create or replace function pitacco_private.local_service_can_launch(p_store uuid)
returns boolean language sql stable security definer set search_path='' as $gate$
 select coalesce(auth.uid() is not null and (public.is_store_manager(p_store) or pitacco_private.staff_has_capability(p_store,'orders.waiter')),false);
$gate$;
revoke all on function pitacco_private.local_service_can_launch(uuid) from public,anon,authenticated,service_role;

-- Minimal chooser: no previous items, customer data, balances, financials or history.
create or replace function public.pitacco_local_service_choices(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $choices$
declare cfg pitacco_private.local_service_settings%rowtype; tables_json jsonb; tabs_json jsonb;
begin
 if not pitacco_private.local_service_can_launch(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into cfg from pitacco_private.local_service_settings where store_id=p_store;
 if not coalesce(cfg.enabled,false) then return '{"enabled":false,"allow_standalone":false,"tables":[],"standalone":[]}'::jsonb;end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'label',t.label,'tab_id',c.id) order by t.label,t.id),'[]'::jsonb)
 into tables_json from pitacco_private.local_service_tables t left join pitacco_private.local_service_tabs c on c.store_id=t.store_id and c.table_id=t.id and c.status='open'
 where t.store_id=p_store and t.active;
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'label',c.label) order by c.label,c.id),'[]'::jsonb)
 into tabs_json from pitacco_private.local_service_tabs c where c.store_id=p_store and c.status='open' and c.table_id is null;
 return jsonb_build_object('enabled',true,'allow_standalone',cfg.allow_standalone,'tables',tables_json,'standalone',tabs_json);
end $choices$;
revoke all on function public.pitacco_local_service_choices(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_choices(uuid) to authenticated;

-- Payment is not selected yet: charge base catalog prices at launch, defer
-- settlement to the separate authorized tab-close transaction. This internal
-- marker is never a public storefront or selectable counter payment method.
create or replace function pitacco_private.local_service_payment_allowed(p_store uuid,p_request uuid,p_method text,p_public text[],p_pdv text[])
returns boolean language sql stable set search_path='' as $allowed$
 select coalesce(p_method='a_definir' and pitacco_private.local_service_can_launch(p_store) and exists(select 1 from pitacco_private.local_service_settings where store_id=p_store and enabled),false);
$allowed$;
revoke all on function pitacco_private.local_service_payment_allowed(uuid,uuid,text,text[],text[]) from public,anon,authenticated,service_role;

create or replace function pitacco_private.local_service_base_price(p_store uuid,p_request uuid,p_method text,p_subtotal numeric,p_discount numeric,p_fee numeric)
returns jsonb language sql stable set search_path='' as $price$ select null::jsonb $price$;
revoke all on function pitacco_private.local_service_base_price(uuid,uuid,text,numeric,numeric,numeric) from public,anon,authenticated,service_role;

-- Retain canonical item/pizza/combo/stock/billing/order validation and
-- request-bound private acceptance. Only change the fixed payment scope.
do $checkout$
declare d text:=pg_get_functiondef('pitacco_private.staff_counter_external_checkout(text,uuid,text,text,text,jsonb,text,text,text)'::regprocedure); n text;
 a text:='FUNCTION pitacco_private.staff_counter_external_checkout(';
 g text:=$g$(p_payment is null or p_payment not in ('dinheiro','cartao_credito','cartao_debito','pix_manual','pix_maquininha','voucher_alelo','voucher_pluxee','voucher_vr','voucher_ticket'))$g$;
begin
 if strpos(d,a)=0 or strpos(d,g)=0 or strpos(d,'pitacco_private.staff_counter_method_allowed(')=0 or strpos(d,'pitacco_private.staff_counter_payment_price(')=0 then raise exception 'Unexpected local service checkout anchor';end if;
 n:=replace(replace(replace(replace(d,a,'FUNCTION pitacco_private.local_service_checkout('),g,$g$p_payment is distinct from 'a_definir'$g$),'pitacco_private.staff_counter_method_allowed(','pitacco_private.local_service_payment_allowed('),'pitacco_private.staff_counter_payment_price(','pitacco_private.local_service_base_price(');
 n:=replace(n,$g$pitacco_private.pos_can_create(m.store_id)$g$,$g$pitacco_private.local_service_can_launch(m.store_id)$g$);
 execute n;
end $checkout$;
revoke all on function pitacco_private.local_service_checkout(text,uuid,text,text,text,jsonb,text,text,text) from public,anon,authenticated,service_role;

create or replace function public.pitacco_local_service_launch(p_store uuid,p_request uuid,p_table uuid,p_tab uuid,p_label text,p_items jsonb,p_notes text,p_expected_cents bigint)
returns jsonb language plpgsql security definer set search_path='' as $launch$
declare actor_id uuid:=auth.uid(); cfg pitacco_private.local_service_settings%rowtype; target pitacco_private.local_service_tabs%rowtype; prior public.orders%rowtype; tid uuid; oid uuid; slug_value text; result jsonb; amount numeric; fingerprint text; label_value text:=btrim(coalesce(p_label,'')); note_value text:=btrim(coalesce(p_notes,'')); printed_note text;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not pitacco_private.local_service_can_launch(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid or p_expected_cents is null or p_expected_cents not between 1 and 1000000
 or jsonb_typeof(p_items) is distinct from 'array' or octet_length(p_items::text)>12000 or char_length(note_value)>900
 or (case when p_table is not null then 1 else 0 end + case when p_tab is not null then 1 else 0 end + case when label_value<>'' then 1 else 0 end)<>1
 then raise exception 'Dados inválidos' using errcode='22023';end if;
 fingerprint:=encode(sha256(convert_to(jsonb_build_array(p_table,p_tab,label_value,p_items,note_value,p_expected_cents)::text,'UTF8')),'hex');
 perform 1 from public.stores where id=p_store for update;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text||p_request::text,0));
 select * into prior from public.orders where store_id=p_store and request_id=p_request;
 if found then
  if exists(select 1 from public.operation_audit a join pitacco_private.local_service_tab_orders l on l.order_id=a.order_id and l.store_id=a.store_id
  where a.store_id=p_store and a.order_id=prior.id and a.actor=actor_id and a.action='local_service_order_launched' and a.details->>'fingerprint'=fingerprint)
  then return jsonb_build_object('order_id',prior.id,'total',prior.gross,'payment_status','pending','local_label',prior.receipt->>'local_service_label');end if;
  raise exception 'Solicitação já utilizada' using errcode='42501';
 end if;
 select * into cfg from pitacco_private.local_service_settings where store_id=p_store;
 if not coalesce(cfg.enabled,false) then raise exception 'Atendimento local desativado' using errcode='55000';end if;
 if p_tab is not null then
  select * into target from pitacco_private.local_service_tabs where id=p_tab and store_id=p_store and status='open' for update;
  if not found then raise exception 'Comanda indisponível. Atualize a seleção.' using errcode='42501';end if;
  tid:=target.id;
 else
  -- A stale vacant-table choice must not silently append to another party's tab.
  tid:=pitacco_private.local_service_open_tab(p_store,p_request,p_table,label_value);
  select * into strict target from pitacco_private.local_service_tabs where id=tid and store_id=p_store for update;
 end if;
 select slug into slug_value from public.public_menu_settings where store_id=p_store and enabled;
 if slug_value is null then raise exception 'Cardápio indisponível';end if;
 printed_note:=(case when target.table_id is null then 'Comanda: ' else 'Mesa: ' end)||target.label||case when note_value<>'' then E'\n'||note_value else '' end;
 result:=pitacco_private.local_service_checkout(slug_value,p_request,'Venda de balcão','','',p_items,'pickup','a_definir',printed_note);
 if result?'error' then raise exception 'Não foi possível registrar o pedido';end if;
 oid:=(result->>'order_id')::uuid;
 if oid is null then raise exception 'Pedido não confirmado';end if;
 select gross into strict amount from public.orders where id=oid and store_id=p_store and request_id=p_request and source='proprio' for update;
 if round(amount*100)::bigint is distinct from p_expected_cents then raise exception 'Valor final alterado; confira os produtos' using errcode='22023';end if;
 if exists(select 1 from public.manual_payments where order_id=oid) then raise exception 'Recebimento inesperado' using errcode='55000';end if;
 update public.orders set receipt=receipt||jsonb_build_object('merchant_sale_mode','mesa','sales_channel','venda_direta','point_of_sale',true,'no_customer',true,'local_service_tab_id',tid,'local_service_label',target.label,'local_service_kind',case when target.table_id is null then 'comanda' else 'mesa' end,'payment_status','pending','payment_confirmed',false,'staff_payment_timing','later') where id=oid and store_id=p_store;
 insert into pitacco_private.local_service_tab_orders(store_id,tab_id,order_id,added_by) values(p_store,tid,oid,actor_id);
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(p_store,oid,actor_id,'local_service_order_launched',jsonb_build_object('tab_id',tid,'fingerprint',fingerprint,'expected_cents',p_expected_cents));
 -- The cloned checkout defers acceptance, so its existing queue sees the
 -- final local-service receipt including table label and pending payment.
 if exists(select 1 from public.acceptance_settings a where a.store_id=p_store and a.source='proprio' and a.mode='automatic' and a.enabled) then
  perform pitacco_private.accept_own_from_checkout(oid,p_request);
 end if;
 return jsonb_build_object('order_id',oid,'total',amount,'payment_status','pending','local_label',target.label);
end $launch$;
revoke all on function public.pitacco_local_service_launch(uuid,uuid,uuid,uuid,text,jsonb,text,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_launch(uuid,uuid,uuid,uuid,text,jsonb,text,bigint) to authenticated;
notify pgrst,'reload schema';
commit;
