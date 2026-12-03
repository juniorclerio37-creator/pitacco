-- Staging: ordinary product modifiers, after the operational-only scope overlay.

begin;

create or replace function public.pitacco_staff_read_module(p_store uuid,p_module text,p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $staff_read_module$
declare result jsonb;
begin
 if p_module is null or p_module not in ('catalog.view','inventory.view','customers.view','reports.view','cash.view','finance.view','cash.manage','couriers.manage','orders.create','store.settings','customers.manage','loyalty.manage','integrations.manage','staff.manage')
 or not coalesce(pitacco_private.staff_has_capability(p_store,p_module),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_offset is null or p_offset not between 0 and 1000000 then raise exception 'Página inválida' using errcode='22023';end if;
 case p_module
 when 'catalog.view' then
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'price',p.price,'active',p.menu_active) order by p.name,p.id),'[]'::jsonb) into result
  from (select id,name,price,menu_active from public.products where store_id=p_store order by name,id limit 50 offset p_offset) p;
 when 'inventory.view' then
  select coalesce(jsonb_agg(jsonb_build_object('id',i.id,'name',i.name,'unit',i.unit,'balance',i.balance,'minimum',i.minimum) order by i.name,i.id),'[]'::jsonb) into result
  from (select id,name,unit,balance,minimum from public.pitacco_ingredients where store_id=p_store order by name,id limit 50 offset p_offset) i;
 when 'customers.view' then
  -- Same own-channel boundary as the merchant CRM. Only basic contact fields,
  -- not marketplace customers, order contents, purchase value or saved addresses.
  with own_rows as (
   select customer_key,customer_name name,phone,created_at last_at from pitacco_private.merchant_customer_order_rows(p_store)
   union all
   select 'phone:'||phone,name,phone,updated_at from public.pitacco_v2_customer_profiles
   where store_id=p_store and phone ~ '^[1-9][0-9](9[0-9]{8}|[2-9][0-9]{7})$'

  ), latest as (
   select distinct on(customer_key) customer_key,name,phone,last_at from own_rows order by customer_key,last_at desc nulls last,name
  ), page as (
   select * from latest order by last_at desc nulls last,customer_key limit 50 offset p_offset
  )
  select coalesce(jsonb_agg(jsonb_build_object('id',customer_key,'name',name,'phone',phone) order by last_at desc nulls last,customer_key),'[]'::jsonb) into result from page;
 when 'reports.view' then
  -- Gross sales aggregates only. This is not the cashflow or profit ledger.
  select coalesce(jsonb_agg(jsonb_build_object('id',s.sale_date::text,'day',s.sale_date,'orders',s.entries,'gross',s.gross) order by s.sale_date desc),'[]'::jsonb) into result
  from (select (created_at at time zone 'America/Sao_Paulo')::date as sale_date,count(*) entries,sum(gross) gross
  from public.orders where store_id=p_store and status in ('accepted','historical')
  and created_at>=(((now() at time zone 'America/Sao_Paulo')::date-29)::timestamp at time zone 'America/Sao_Paulo')
  and created_at<(((now() at time zone 'America/Sao_Paulo')::date+1)::timestamp at time zone 'America/Sao_Paulo')
  group by 1 order by 1 desc limit 50 offset p_offset) s;

 when 'cash.view' then
  -- Recorded receipts, not drawer cash or orders merely marked as accepted.
  select coalesce(jsonb_agg(jsonb_build_object('id',s.receipt_date::text,'day',s.receipt_date,'entries',s.entries,'amount',s.amount) order by s.receipt_date desc),'[]'::jsonb) into result
  from (select (recorded_at at time zone 'America/Sao_Paulo')::date as receipt_date,count(*) as entries,sum(amount) as amount
  from public.store_payment_receipts where store_id=p_store
  and recorded_at>=(((now() at time zone 'America/Sao_Paulo')::date-29)::timestamp at time zone 'America/Sao_Paulo')
  and recorded_at<(((now() at time zone 'America/Sao_Paulo')::date+1)::timestamp at time zone 'America/Sao_Paulo')
  group by 1 order by 1 desc limit 50 offset p_offset) s;
 when 'finance.view' then
  -- Accrual and receipts are separate measures; do not add them together.
  with bounds as (
   select (((now() at time zone 'America/Sao_Paulo')::date-29)::timestamp at time zone 'America/Sao_Paulo') as start_at,
   (((now() at time zone 'America/Sao_Paulo')::date+1)::timestamp at time zone 'America/Sao_Paulo') as end_at
  ), metrics as (
   select 1 as rank_value,'vendas'::text as metric,coalesce(sum(o.gross),0) as amount,count(*) as entries from public.orders o cross join bounds b
   where o.store_id=p_store and o.status in ('accepted','historical') and o.created_at>=b.start_at and o.created_at<b.end_at
   union all select 2,'taxas',coalesce(sum(o.fees),0),count(*) from public.orders o cross join bounds b
   where o.store_id=p_store and o.status in ('accepted','historical') and o.created_at>=b.start_at and o.created_at<b.end_at
   union all select 3,'recebimentos',coalesce(sum(r.amount),0),count(*) from public.store_payment_receipts r cross join bounds b
   where r.store_id=p_store and r.recorded_at>=b.start_at and r.recorded_at<b.end_at
   union all select 4,'despesas',coalesce(sum(e.amount),0),count(*) from public.expenses e cross join bounds b
   where e.store_id=p_store and e.created_at>=b.start_at and e.created_at<b.end_at
   union all select 5,'acertos_entregadores',coalesce(sum(p.amount),0),count(*) from public.pitacco_courier_payouts p cross join bounds b
   where p.store_id=p_store and p.created_at>=b.start_at and p.created_at<b.end_at
  ), page as (select * from metrics order by rank_value limit 50 offset p_offset)
  select coalesce(jsonb_agg(jsonb_build_object('id',metric,'metric',metric,'amount',amount,'entries',entries) order by rank_value),'[]'::jsonb) into result from page;

 when 'cash.manage' then

  select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'number',left(coalesce(nullif(o.receipt->>'display_number',''),o.id::text),80),'amount',o.gross) order by o.created_at desc,o.id),'[]'::jsonb) into result
  from (select x.* from public.orders x where x.store_id=p_store and pitacco_private.staff_cash_pickup_eligible(x)
  order by x.created_at desc,x.id limit 50 offset p_offset) o;
 when 'couriers.manage' then
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'active',c.active,'available',c.available) order by c.name,c.id),'[]'::jsonb) into result
  from (select id,name,active,available from public.couriers where store_id=p_store and fleet_type='propria' order by name,id limit 50 offset p_offset) c;

 when 'orders.create' then
  -- The module gate above checks orders.create without exposing order lists.
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'price',p.price,'option_groups',
    coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'name',g.name,'min',g.min_select,'max',g.max_select,'options',
      coalesce((select jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'price',o.additional_price) order by o.sort_order,o.name,o.id)
      from public.product_options o where o.store_id=p_store and o.group_id=g.id and o.available),'[]'::jsonb))
    order by g.sort_order,g.name,g.id) from public.product_option_groups g where g.store_id=p_store and g.product_id=p.id and g.enabled),'[]'::jsonb))
    order by p.name,p.id),'[]'::jsonb) into result
  from (select p.id,p.name,p.price from public.products p where p.store_id=p_store and p.menu_active
  and not exists(select 1 from pitacco_private.pizza_catalog pc where pc.product_id=p.id)
  and not exists(select 1 from pitacco_private.combo_catalog cc where cc.product_id=p.id)
  order by p.name,p.id limit 50 offset p_offset) p;
 when 'store.settings' then
  select coalesce(jsonb_agg(jsonb_build_object('id',h.store_id,'name','Cardápio digital','paused',h.paused,'revision',h.revision,'accepts_scheduled',h.accepts_scheduled)),'[]'::jsonb) into result
  from (select store_id,paused,revision,accepts_scheduled from public.pitacco_store_hours where store_id=p_store limit 1 offset p_offset) h;

 when 'customers.manage' then
  if not coalesce(pitacco_private.staff_has_capability(p_store,'customers.view'),false) then raise exception 'Sem permissão' using errcode='42501';end if;
  with own_rows as (
   select phone,customer_name as name,created_at as last_at from pitacco_private.merchant_customer_order_rows(p_store) where phone ~ '^[0-9]{10,11}$'
   union all select phone,name,updated_at from public.pitacco_v2_customer_profiles where store_id=p_store and phone ~ '^[0-9]{10,11}$'
  ), latest as (
   select distinct on(phone) phone,name,last_at from own_rows order by phone,last_at desc nulls last,name
  ), page as (select * from latest order by last_at desc nulls last,phone limit 50 offset p_offset)
  select coalesce(jsonb_agg(jsonb_build_object('id',p.phone,'name',p.name,'phone',p.phone,'note',coalesce(n.note,''),'revision',coalesce(n.revision,0)) order by p.last_at desc nulls last,p.phone),'[]'::jsonb)
  into result from page p left join pitacco_private.staff_customer_notes n on n.store_id=p_store and n.phone=p.phone;
 when 'loyalty.manage' then
  if not pitacco_private.loyalty_available(p_store) then return '[]'::jsonb;end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.code,'title',c.title,'active',c.active) order by c.code,c.id),'[]'::jsonb) into result
  from (select id,code,title,active from public.loyalty_coupons where store_id=p_store and kind='coupon' and target_customer_id is null and reward_request_id is null order by code,id limit 50 offset p_offset) c;

 when 'integrations.manage' then
  -- Configuration indicators are not a connectivity test. Never return merchant
  -- identifiers, credentials, OAuth data, or payment keys.
  with items as (
   select 'provider:'||p.provider as id,p.provider as name,'payment'::text as kind,case when p.requested_enabled then 'requested_enabled' else 'not_requested' end as state,false as can_withdraw
   from public.pitacco_store_payment_providers p where p.store_id=p_store
   union all
   select 'ifood:configuration','iFood','marketplace',case when exists(select 1 from pitacco_private.ifood_merchants m where m.store_id=p_store and m.enabled and not m.test_only) then 'configured' else 'not_configured' end,false
   union all
   select r.id::text,'Solicitação iFood','ifood_request',r.state,r.state='pending' and r.reviewed_by is null
   from pitacco_private.ifood_central_requests r where r.store_id=p_store
  ), page as (select * from items order by kind,id limit 50 offset p_offset)
  select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'kind',kind,'state',state,'can_withdraw',can_withdraw) order by kind,id),'[]'::jsonb) into result from page;
 when 'staff.manage' then
  select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.display_name,'revision',p.revision,'active',b.proposal_revision=p.revision) order by p.display_name,p.id),'[]'::jsonb) into result
  from (select x.* from pitacco_private.staff_access_proposals x where x.store_id=p_store and x.status='pending'
  and pitacco_private.staff_operational_revoke_allowed(x.permissions)
  and exists(select 1 from pitacco_private.staff_access_bindings y where y.proposal_id=x.id and y.proposal_revision=x.revision and y.user_id<>auth.uid())
  order by x.display_name,x.id limit 50 offset p_offset) p
  join pitacco_private.staff_access_bindings b on b.proposal_id=p.id and b.proposal_revision=p.revision;
 end case;
 return result;
end $staff_read_module$;

create or replace function public.pitacco_staff_create_pickup_cart(p_store uuid,p_request uuid,p_items jsonb,p_customer text,p_phone text,p_notes text)
returns uuid language plpgsql security definer set search_path='' as $staff_cart$
declare actor_id uuid:=auth.uid(); result jsonb; oid uuid; customer_value text:=btrim(coalesce(p_customer,'')); phone_value text:=pitacco_private.loyalty_normal_phone(p_phone); notes_value text:=btrim(coalesce(p_notes,'')); prior public.orders%rowtype; fingerprint text; entry jsonb; pid uuid; qty integer; opts jsonb; opt jsonb; item_count integer; total_qty integer:=0; normalized jsonb:='[]'::jsonb;
begin
 if actor_id is null then raise exception 'Sem permissão' using errcode='42501';end if;
 perform 1 from pitacco_private.staff_access_proposals p join pitacco_private.staff_access_bindings b on b.proposal_id=p.id
 where p.store_id=p_store and b.user_id=actor_id for share of p,b;
 if not coalesce(pitacco_private.staff_has_capability(p_store,'orders.create'),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid
 or char_length(customer_value) not between 2 and 120 or coalesce(phone_value,'') !~ '^[1-9][0-9](9[0-9]{8}|[2-9][0-9]{7})$'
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
 fingerprint:=encode(sha256(convert_to(jsonb_build_array(normalized,customer_value,phone_value,notes_value)::text,'UTF8')),'hex');
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text||p_request::text,0));
 select * into prior from public.orders where store_id=p_store and request_id=p_request;
 if found then
  if exists(select 1 from public.operation_audit a where a.store_id=p_store and a.order_id=prior.id and a.actor=actor_id and a.action='staff_pickup_cart_created' and a.details->>'fingerprint'=fingerprint)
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
 result:=pitacco_private.staff_checkout_core(p_store,p_request,'retirada',customer_value,phone_value,'',normalized,'dinheiro',notes_value,'',null,null);
 if result?'error' then raise exception 'Não foi possível registrar o pedido';end if;
 oid:=(result->>'order_id')::uuid;
 if oid is null or not exists(select 1 from public.orders where id=oid and store_id=p_store and request_id=p_request and source='proprio') then raise exception 'Pedido não confirmado';end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(p_store,oid,actor_id,'staff_pickup_cart_created',jsonb_build_object('fingerprint',fingerprint,'items',item_count,'units',total_qty));
 return oid;
end $staff_cart$;

notify pgrst,'reload schema';

commit;

