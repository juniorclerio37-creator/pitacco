-- Flex: exclude freight discounts from the product discount and use the
-- same exact contract interval for accrual preview and weekly closing.
-- Existing issued invoices retain the old formula, including paid invoices.
-- Reconciliation of historical differences is an explicit commercial action.
do $freeze$
begin
 if to_regclass('pitacco_private.flex_commission_legacy_periods') is null then
  create table pitacco_private.flex_commission_legacy_periods(
   contract_id uuid not null references pitacco_private.commercial_contracts(id),
   period_end date not null,
   primary key(contract_id,period_end));
  insert into pitacco_private.flex_commission_legacy_periods(contract_id,period_end)
   select contract_id,period_end from pitacco_private.commercial_invoices where kind='commission'
   on conflict do nothing;
 end if;
end $freeze$;
alter table pitacco_private.flex_commission_legacy_periods enable row level security;
revoke all on pitacco_private.flex_commission_legacy_periods from public,anon,authenticated,service_role;

create or replace function pitacco_private.commission_product_base_by_source(p_source text,p_receipt jsonb)
returns bigint language plpgsql immutable set search_path='' as $source_base$
declare product_discount numeric; freight_discount numeric; total_discount numeric;
begin
 if p_source is distinct from 'ifood' then return pitacco_private.commission_product_base(p_receipt);end if;
 -- iFood total.benefits includes DELIVERY_FEE benefits. The ingestion
 -- explicitly stores delivery_fee_discount separately; don't subtract it twice.
 if jsonb_typeof(p_receipt) is distinct from 'object'
 or coalesce(p_receipt->>'discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then return null;end if;
 total_discount:=(p_receipt->>'discount')::numeric;
 if not (p_receipt?'delivery_fee_discount') then
  -- Old payloads with no benefits are unambiguous; otherwise require review.
  if total_discount=0 then return pitacco_private.commission_product_base(p_receipt);end if;
  return null;
 end if;
 if coalesce(p_receipt->>'delivery_fee_discount','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then return null;end if;
 freight_discount:=(p_receipt->>'delivery_fee_discount')::numeric;
 if freight_discount>total_discount then return null;end if;
 if freight_discount>0 then
  if coalesce(p_receipt->>'delivery_fee_original',p_receipt->>'delivery_fee','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' then return null;end if;
  if freight_discount>coalesce(p_receipt->>'delivery_fee_original',p_receipt->>'delivery_fee')::numeric then return null;end if;
 end if;
 product_discount:=total_discount-freight_discount;
 -- Preserve the existing fail-closed refund/cancelled item checks and subtotal validation.
 return pitacco_private.commission_product_base(jsonb_set(p_receipt,'{discount}',to_jsonb(product_discount),false));
end $source_base$;
revoke all on function pitacco_private.commission_product_base_by_source(text,jsonb) from public,anon,authenticated,service_role;

create or replace function pitacco_private.flex_commission_legacy_period(p_contract uuid,p_period_end date)
returns boolean language sql stable set search_path='' as $legacy$
 select exists(select 1 from pitacco_private.flex_commission_legacy_periods where contract_id=p_contract and period_end=p_period_end);
$legacy$;
revoke all on function pitacco_private.flex_commission_legacy_period(uuid,date) from public,anon,authenticated,service_role;

do $patch$
declare d text; anchor text; base_call constant text:='pitacco_private.commission_product_base(o.receipt)';
begin
 select pg_get_functiondef('pitacco_private.refresh_flex_commission_closings()'::regprocedure) into d;
 if strpos(d,base_call)=0 then raise exception 'Flex closing base changed';end if;
 d:=replace(d,base_call,'(case when pitacco_private.flex_commission_legacy_period(c.id,wed) then pitacco_private.commission_product_base(o.receipt) else pitacco_private.commission_product_base_by_source(o.source,o.receipt) end)');
 execute d;

 select pg_get_functiondef('pitacco_private.commercial_amount_calculate(uuid,date)'::regprocedure) into d;
 -- Function bodies can contain CRLF when the fixture is loaded on Windows.
 d:=replace(d,E'\r\n',E'\n');
 if strpos(d,base_call)=0 then raise exception 'Flex preview base changed';end if;
 d:=replace(d,base_call,'(case when pitacco_private.flex_commission_legacy_period(c.id,period_end) then pitacco_private.commission_product_base(o.receipt) else pitacco_private.commission_product_base_by_source(o.source,o.receipt) end)');
 anchor:='o.created_at>=greatest(period_start,c.effective_from,trial_end)::timestamp at time zone ''America/Sao_Paulo''';
 if strpos(d,anchor)=0 then raise exception 'Flex preview lower bound changed';end if;
 d:=replace(d,anchor,'o.created_at>=greatest(greatest(period_start,c.effective_from,trial_end)::timestamp at time zone ''America/Sao_Paulo'',c.valid_from_at)');
 anchor:='o.created_at<period_end::timestamp at time zone ''America/Sao_Paulo''';
 if strpos(d,anchor)=0 then raise exception 'Flex preview upper bound changed';end if;
 d:=replace(d,anchor,'o.created_at<least(period_end::timestamp at time zone ''America/Sao_Paulo'',coalesce(c.valid_until_at,''infinity''::timestamptz))');
 anchor:='and coalesce(o.preparation_status,'''')<>''completed'';';
 if strpos(d,anchor)=0 then raise exception 'Flex preview unfinished guard changed';end if;
 d:=replace(d,'and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status in (''cancelada'',''entregue''))'||E'\n   '||anchor,
 'and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status=''cancelada'') and (o.status=''pending'' or (coalesce(o.preparation_status,'''')<>''completed'' and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status=''entregue'')));');
 if strpos(d,'and coalesce(o.preparation_status,'''')<>''completed'';')>0 then raise exception 'Flex preview unfinished replacement failed';end if;
 anchor:='cc.effective_from<=day';
 if strpos(d,anchor)=0 then raise exception 'Flex preview contract selection changed';end if;
 d:=replace(d,anchor,anchor||' and (cc.valid_from_at is null or cc.valid_from_at<least((day+1)::timestamp at time zone ''America/Sao_Paulo'',now()+interval ''1 microsecond''))');
 execute d;
end $patch$;
notify pgrst,'reload schema';
