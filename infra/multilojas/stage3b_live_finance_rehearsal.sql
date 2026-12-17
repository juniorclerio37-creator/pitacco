-- CLONE ONLY. Financial scope integration derived from live production export.
-- Do not run on production. Preserves payment mode, amount, freshness, collection,
-- and reconciliation formula; selects only the corresponding account ledger.
SET LOCAL plpgsql.check_asserts=on;
DO $pre$
BEGIN
 IF current_setting('pitacco.multilojas_rehearsal',true) IS DISTINCT FROM 'isolated'
 OR to_regprocedure('pitacco_private.food99_operational_admit_common_v2(uuid,uuid,uuid,text,bigint,jsonb)') IS NULL
 OR EXISTS(SELECT 1 FROM public.orders)
 OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 OR (SELECT count(*) FROM pg_constraint WHERE conname='multilojas_stage2_hold' AND convalidated
 AND conrelid IN ('pitacco_private.marketplace_intake_rollout_v2'::regclass,'pitacco_private.marketplace_99food_scope_v2'::regclass,'pitacco_private.marketplace_99food_runtime_v2'::regclass))<>3
 THEN RAISE EXCEPTION 'EMPTY_REHEARSAL_REQUIRED'; END IF;
END $pre$;
CREATE TEMP TABLE ml3bfin_hashes(signature text,expected text) ON COMMIT DROP;
INSERT INTO ml3bfin_hashes VALUES
('pitacco_private.courier_payment_details(jsonb,numeric)','c905e5d7a48dce61278f1471dc14d668'),
('pitacco_private.food99_prod_payment_ready(jsonb,numeric,uuid)','3e56affad0991e463c0362e1f9f41afc'),
('pitacco_private.food99_native_completion_eligible(uuid,uuid,uuid,jsonb)','08a5f9f406b36af855221b51e762ceb6'),
('pitacco_private.food99_verify_operational_payment(jsonb)','33aa7597ad26ff9eadd2078033563a24'),
('pitacco_private.food99_finalize_completed_finance(jsonb)','09bf47a337676cf8c84dc9e4103eb385');
CREATE TEMP TABLE ml3bfin_before ON COMMIT DROP AS
SELECT p.oid,pg_get_functiondef(p.oid) AS definition,p.proacl,p.proowner FROM pg_proc p JOIN pg_namespace ns ON ns.oid=p.pronamespace
WHERE ns.nspname IN ('public','pitacco_private') AND p.prokind IN ('f','p');
DO $hash$
DECLARE r record;
BEGIN
 FOR r IN SELECT * FROM pg_temp.ml3bfin_hashes LOOP
  IF md5(pg_get_functiondef(to_regprocedure(r.signature))) IS DISTINCT FROM r.expected
  THEN RAISE EXCEPTION 'LIVE_DEFINITION_CHANGED: %',r.signature; END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM pg_depend d JOIN pg_class c ON c.oid=d.objid
 WHERE d.classid='pg_class'::regclass AND d.refclassid='pg_proc'::regclass
 AND d.refobjid IN ('pitacco_private.courier_payment_details(jsonb,numeric)'::regprocedure,'pitacco_private.food99_prod_payment_ready(jsonb,numeric,uuid)'::regprocedure)
 AND c.relkind IN ('i','I'))
 THEN RAISE EXCEPTION 'PAYMENT_EXPRESSION_INDEX_REQUIRES_REVIEW'; END IF;
END $hash$;

CREATE FUNCTION pitacco_private.marketplace_99food_payment_evidence_v2(p_receipt jsonb)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $proof$
 SELECT coalesce(p_receipt?'marketplace_connection_id' AND EXISTS(
  SELECT 1 FROM pitacco_private.marketplace_99food_operational_finance_v2 f
  JOIN public.orders o ON o.id=f.order_id AND o.store_id=f.store_id AND o.request_id=f.request_id
  JOIN pitacco_private.food99_production_admissions a ON a.order_id=f.order_id AND a.store_id=f.store_id
   AND a.request_id=f.request_id AND a.provider_order_id=f.provider_order_id AND a.event_digest=f.event_digest
  WHERE f.connection_id::text=p_receipt->>'marketplace_connection_id'
  AND f.provider_order_id=p_receipt->>'external_order_id'
  AND f.state='unreconciled' AND f.operational_payment_patch IS NOT NULL
  AND o.receipt IS NOT DISTINCT FROM p_receipt AND o.gross IS NULL AND o.fees IS NULL
  AND pitacco_private.marketplace_99food_persisted_scope_v2(o.id,o.store_id)
 ),false);
$proof$;
REVOKE ALL ON FUNCTION pitacco_private.marketplace_99food_payment_evidence_v2(jsonb) FROM public,anon,authenticated,service_role;
-- The existing courier payment classifier has explicit courier host access.
-- For clone tests, permit this proof-only helper to the same trusted host
-- and application roles, not direct table access; final role-path audit required.
GRANT EXECUTE ON FUNCTION pitacco_private.marketplace_99food_payment_evidence_v2(jsonb) TO pitacco_99food_courier,authenticated,service_role;

CREATE OR REPLACE FUNCTION pitacco_private.courier_payment_details(p_receipt jsonb, p_total numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare
 r jsonb:=coalesce(p_receipt,'{}'::jsonb);
 m text;
 s text;
 timing text;
 amount numeric:=coalesce(p_total,0);
 changeto numeric:=null;
 already boolean;
 providerpaid boolean;
 collect boolean;
 amttext text;
 changetext text;
begin
 -- 99FOOD_UNRECONCILED_PAYMENT_GUARD_V1
 
 if r->>'source'='99food' and r->>'environment'='production' and r->>'provider_finance_state'='unreconciled' then
  -- Only the independently verified operational payment may be used.
  -- Do not use total, commission, payment aliases or estimated amounts.
  if r->'provider_operational_payment_verified'='true'::jsonb
   and r->'provider_payment_review'='false'::jsonb
   and r->>'logistics' in ('loja','marketplace')
   and r->'is_test'='false'::jsonb and r->'test'='false'::jsonb and r->'provider_sandbox'='false'::jsonb
   and (case when r?'marketplace_connection_id'
    then pitacco_private.marketplace_99food_payment_evidence_v2(r)
    else (r->>'provider_app_id'='5764607618813790295'
     and r->>'provider_shop_id'='5764608224175853542'
     and r->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9') end)
   and jsonb_typeof(r->'amount_to_collect')='number'
   and coalesce(r->>'amount_to_collect','') ~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
  then
   amount:=(r->>'amount_to_collect')::numeric;
   if r->'payment_online'='true'::jsonb and r->>'payment' in ('PIX','ONLINE')
    and r->>'payment_status'='paid' and amount=0
    and r->'payment_on_delivery'='false'::jsonb and r->'collect_on_delivery'='false'::jsonb
    and not (r ? 'courier_collection')
   then
    return pg_catalog.jsonb_build_object('state','paid','method',case when r->>'payment'='PIX' then 'Pix' else 'Online' end,
     'amount',0,'change_for',null,'change_due',null,'received_by_courier',false,'received_at',null);
   elsif r->'payment_online'='false'::jsonb and r->>'payment_status' in ('pending','paid')
    and r->>'payment' in ('CASH','card_on_delivery')
    and coalesce(r->>'provider_pay_channel','') in ('153','154','262','263','264')
    and (r->>'payment'='CASH')=(r->>'provider_pay_channel'='153')
   then
    m:=case when r->>'payment'='CASH' then 'Dinheiro' else 'Cartão na entrega' end;
    if r->>'logistics'='marketplace' and amount=0
     and r->'payment_on_delivery'='false'::jsonb and r->'collect_on_delivery'='false'::jsonb
     and r->'provider_platform_payment_on_delivery'='true'::jsonb
     and not (r ? 'courier_collection')
    then
     return pg_catalog.jsonb_build_object('state','no_collect','method','Sem cobrança pelo entregador próprio',
      'amount',null,'change_for',null,'change_due',null,'received_by_courier',false,'received_at',null);
    elsif r->>'logistics'='loja' and amount>0
     and r->'payment_on_delivery'='true'::jsonb and r->'collect_on_delivery'='true'::jsonb
     and r->'provider_platform_payment_on_delivery'='false'::jsonb
    then
     changeto:=null;
     if r ? 'change_for' then
      if r->>'payment'<>'CASH' or jsonb_typeof(r->'change_for') is distinct from 'number'
       or coalesce(r->>'change_for','') !~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
       or (r->>'change_for')::numeric<amount
      then
       return pg_catalog.jsonb_build_object('state','unknown','method','Não informada','amount',null,
        'change_for',null,'change_due',null,'received_by_courier',false,'received_at',null);
      end if;
      changeto:=(r->>'change_for')::numeric;
     end if;
     already:=coalesce(r#>'{courier_collection,received}'='true'::jsonb,false)
      and coalesce(r#>>'{courier_collection,courier_id}','') ~ '^[a-f0-9-]{36}$'
      and nullif(r#>>'{courier_collection,received_at}','') is not null
      and r#>'{courier_collection,amount}'=to_jsonb(amount)
      and r#>>'{courier_collection,confirmation}'='declared_by_courier';
     return pg_catalog.jsonb_build_object('state',case when already then 'paid' else 'collect' end,'method',m,
      'amount',amount,'change_for',changeto,'change_due',case when changeto is not null then changeto-amount end,
      'received_by_courier',already,'received_at',case when already then r#>>'{courier_collection,received_at}' end);
    end if;
   end if;
  end if;
  -- Retain the original fail-closed unknown return below.

  return pg_catalog.jsonb_build_object('state','unknown','method','Não informada','amount',null,'change_for',null,'change_due',null,'received_by_courier',false,'received_at',null);
 end if;

 -- Isolamento: o entregador não recebe a modalidade fiado, limite nem saldo.
 if lower(coalesce(r->>'payment',''))='fiado' or
   lower(coalesce(r->>'payment_method',''))='fiado' then
  return pg_catalog.jsonb_build_object(
   'state','no_collect','method','Sem cobrança na entrega',
   'amount',null,'change_for',null,'change_due',null,
   'received_by_courier',false,'received_at',null);
 end if;
 m:=lower(pg_catalog.btrim(coalesce(nullif(r->>'payment_method',''),nullif(r->'payment'->>'method',''),
   case when jsonb_typeof(r->'payment')='string' then r->>'payment' else null end,
   nullif(r->>'payment_type',''),'')));
 s:=lower(pg_catalog.btrim(coalesce(nullif(r->>'payment_status',''),r->'payment'->>'status','')));
 timing:=lower(coalesce(r->>'payment_timing','')||' '||coalesce(r->>'payment_when','')||' '||
   coalesce(r->>'payment_location','')||' '||coalesce(r->>'payment_channel',''));
 already:=coalesce(r->'courier_collection'->>'received','false')='true';
 providerpaid:=coalesce(r->>'payment_confirmed','false')='true' or coalesce(r->>'paid','false')='true'
    or coalesce(r->>'is_paid','false')='true'
    or s in ('paid','approved','captured','confirmed','settled','pago','aprovado');
 collect:=not (already or providerpaid) and (
    coalesce(r->>'payment_on_delivery','false')='true'
    or coalesce(r->>'collect_on_delivery','false')='true'
    or timing ~ '(entrega|delivery|on.arrival|na_entrega|offline)'
    or m ~ '(^|[^a-z])(dinheiro|cash|cod|na entrega)([^a-z]|$)'
    or m in ('cartao_entrega','cartao_na_entrega','card_on_delivery','cartao_credito','cartao_debito','pix_maquininha','voucher_alelo','voucher_pluxee','voucher_vr','voucher_ticket')
 );
 if coalesce(r->>'payment_on_delivery','')='false' and coalesce(r->>'collect_on_delivery','')='false'
   then collect:=false;
 end if;
 amttext:=coalesce(nullif(r->>'amount_to_collect',''),nullif(r->>'amount_due',''));
 if amttext is not null and amttext ~ '^[0-9]+(\.[0-9]{1,2})?$'
    then amount:=amttext::numeric; end if;
 -- Campos novos são estruturados; para pedidos anteriores, ler a
 -- observação explícita apenas em pagamento por dinheiro.
 changeto:=pitacco_private.cash_change_for(r,amount);
 return pg_catalog.jsonb_build_object(
  'state',case when already or providerpaid then 'paid'
    when collect and amount>0 then 'collect' else 'unknown' end,
  'method',case
    when m in ('cartao_entrega','cartao_na_entrega','card_on_delivery') then 'Cartão na entrega'
    when m in ('dinheiro','cash','cod') then 'Dinheiro'
    when m in ('pix','pix_manual') then 'Pix'
    when m in ('cartao','card') then 'Cartão'
    when m in ('credit_card','cartao_credito','credit') or m like '%credit%' then 'Cartão de crédito'
    when m in ('debit_card','cartao_debito','debit') or m like '%debit%' then 'Cartão de débito'
    when m='pix_maquininha' then 'Pix na maquininha' when m='voucher_alelo' then 'Vale-refeição — Alelo' when m='voucher_pluxee' then 'Vale-refeição — Pluxee' when m='voucher_vr' then 'Vale-refeição — VR' when m='voucher_ticket' then 'Vale-refeição — Ticket' when m='online' then 'Online'
    when m='' then 'Não informada' else left(m,70) end,
  'amount',amount,'change_for',changeto,
  'change_due',case when changeto is not null then greatest(changeto-amount,0) else null end,
  'received_by_courier',already,
  'received_at',r->'courier_collection'->>'received_at'
 );
end $function$
;
CREATE OR REPLACE FUNCTION pitacco_private.food99_prod_payment_ready(p_receipt jsonb, p_total numeric, p_courier uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select coalesce(pitacco_private.courier_payment_details(p_receipt,p_total)->>'state'='paid'
 and ((p_receipt->>'payment' in ('PIX','ONLINE')
 and p_receipt->>'payment_status'='paid'
 and p_receipt->'payment_on_delivery'='false'::jsonb
 and p_receipt->'collect_on_delivery'='false'::jsonb
 and p_receipt->'amount_to_collect'='0'::jsonb
 and not (p_receipt ? 'courier_collection'))
 or (p_receipt->>'payment' in ('CASH','card_on_delivery')
 and p_receipt->'payment_on_delivery'='true'::jsonb
 and p_receipt->'collect_on_delivery'='true'::jsonb
 and pitacco_private.courier_payment_details(p_receipt,p_total)->>'received_by_courier'='true'
 and p_receipt->'courier_collection'->>'courier_id'=p_courier::text)),false)
$function$
;
CREATE OR REPLACE FUNCTION pitacco_private.food99_native_completion_eligible(p_order uuid, p_store uuid, p_request uuid, p_receipt jsonb)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select case when coalesce(p_receipt?'marketplace_connection_id',false) then
  pitacco_private.marketplace_99food_native_completion_eligible_v2(p_order,p_store,p_request,p_receipt)
 else coalesce(
 (p_receipt->>'provider_finance_state' is distinct from 'unreconciled'
 and pitacco_private.food99_native_financial_basis(p_receipt) is not null)
 or (
 p_store='8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid
 and p_receipt->>'source'='99food' and p_receipt->>'environment'='production'
 and p_receipt->>'logistics'='marketplace'
 and p_receipt->>'provider_app_id'='5764607618813790295'
 and p_receipt->>'provider_shop_id'='5764608224175853542'
 and p_receipt->>'provider_app_shop_id'=p_store::text
 and p_receipt->'is_test'='false'::jsonb and p_receipt->'test'='false'::jsonb
 and p_receipt->'provider_sandbox'='false'::jsonb
 and p_receipt->>'provider_finance_state'='unreconciled'
 and p_receipt->'provider_operational_verified'='true'::jsonb
 and exists(
  select 1 from pitacco_private.food99_operational_finance f
  join pitacco_private.food99_production_admissions a
   on a.order_id=f.order_id and a.store_id=f.store_id and a.request_id=f.request_id
   and a.provider_order_id=f.provider_order_id and a.event_digest=f.event_digest
  join public.orders o on o.id=f.order_id and o.store_id=f.store_id and o.request_id=f.request_id
  where f.order_id=p_order and f.store_id=p_store and f.request_id=p_request
  and f.provider_order_id=p_receipt->>'external_order_id' and f.state='unreconciled'
  and o.source='99food' and o.gross is null and o.fees is null
  and o.receipt is not distinct from p_receipt
 )),false) end
$function$
;
CREATE FUNCTION pitacco_private.food99_verify_payment_common_v2(p_connection uuid,p_store uuid,p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 s constant uuid:=coalesce(p_store,'8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid);
 f record;
 o public.orders%rowtype; saved public.orders%rowtype;
 oid text; req uuid; dg text; ep bigint; ps integer; patch jsonb; r jsonb; method text; channel bigint;
 amount numeric; change numeric;
 keys constant text[]:=array['payment','payment_online','payment_status','collect_on_delivery','payment_on_delivery',
 'amount_to_collect','provider_platform_payment_on_delivery','provider_platform_store_collection','change_for',
 'provider_pay_channel','provider_operational_payment_verified','provider_payment_review'];
begin
 if jsonb_typeof(p) is distinct from 'object' or p->>'store_id' is distinct from s::text
 or p->'accounting_authorized' is distinct from 'false'::jsonb or p->'database_write_allowed' is distinct from 'false'::jsonb
 or coalesce(p->>'provider_order_id','')!~'^[1-9][0-9]{0,18}$'
 or coalesce(p->>'event_digest','')!~'^[a-f0-9]{64}$'
 or coalesce(p->>'observed_epoch','')!~'^[0-9]{10}$'
 or coalesce(p->>'provider_status','') not in ('100','200','400','500','600')
 or jsonb_typeof(p->'payment_patch') is distinct from 'object'
 then raise exception 'OP_PAYMENT_SCOPE';end if;
 oid:=p->>'provider_order_id';req:=(p->>'request_id')::uuid;dg:=p->>'event_digest';ep:=(p->>'observed_epoch')::bigint;
 ps:=(p->>'provider_status')::integer;patch:=p->'payment_patch';
 if req is null or ep not between extract(epoch from clock_timestamp())-60 and extract(epoch from clock_timestamp())+5
 or exists(select 1 from jsonb_object_keys(patch) k where not(k=any(keys)))
 or patch->'provider_operational_payment_verified' is distinct from 'true'::jsonb
 or patch->'provider_payment_review' is distinct from 'false'::jsonb
 or jsonb_typeof(patch->'payment_online') is distinct from 'boolean'
 or jsonb_typeof(patch->'collect_on_delivery') is distinct from 'boolean'
 or jsonb_typeof(patch->'payment_on_delivery') is distinct from 'boolean'
 or jsonb_typeof(patch->'provider_platform_payment_on_delivery') is distinct from 'boolean'
 or jsonb_typeof(patch->'amount_to_collect') is distinct from 'number'
 or jsonb_typeof(patch->'provider_pay_channel') is distinct from 'number'
 or coalesce(patch->>'provider_pay_channel','')!~'^[1-9][0-9]{0,12}$'
 then raise exception 'OP_PAYMENT_PATCH';end if;
 method:=patch->>'payment';channel:=(patch->>'provider_pay_channel')::bigint;
 amount:=(patch->>'amount_to_collect')::numeric;
 if amount<0 or amount>10000000000 or amount<>round(amount,2) then raise exception 'OP_PAYMENT_AMOUNT';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||s::text||':'||oid,0));
 if p_connection is null then
  select * into f from pitacco_private.food99_operational_finance where store_id=s and provider_order_id=oid for update;
 else
  select * into f from pitacco_private.marketplace_99food_operational_finance_v2 where connection_id=p_connection and store_id=s and provider_order_id=oid for update;
 end if;
 if not found or f.request_id is distinct from req or f.event_digest is distinct from dg then raise exception 'OP_PAYMENT_JOURNAL';end if;
 select * into strict o from public.orders where id=f.order_id for update;
 if o.store_id is distinct from s or o.request_id is distinct from req or o.source is distinct from '99food'
 or o.receipt->>'external_order_id' is distinct from oid or o.receipt->>'environment' is distinct from 'production'
 or (p_connection is not null and (o.receipt->>'marketplace_connection_id' is distinct from p_connection::text
  or not pitacco_private.marketplace_99food_persisted_scope_v2(o.id,s)))
 or (p_connection is null and o.receipt?'marketplace_connection_id')
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=s
 and a.request_id=req and a.event_digest=dg and a.provider_order_id=oid)
 then raise exception 'OP_PAYMENT_IDENTITY';end if;
 if f.operational_payment_patch is not null then
  if f.operational_payment_patch is distinct from patch then raise exception 'OP_PAYMENT_ALREADY_VERIFIED_CONFLICT';end if;
  return jsonb_build_object('status','duplicate');
 end if;
 if f.state<>'unreconciled' or o.gross is not null or o.fees is not null
 or o.status not in ('pending','accepted')
 or (o.preparation_status='completed' and not (o.status='accepted' and o.receipt->>'logistics'='marketplace' and ps=600))
 or (ps=600 and not (o.status='accepted' and o.preparation_status='completed' and o.receipt->>'logistics'='marketplace'))
 or o.receipt->'provider_status' is distinct from to_jsonb(ps)
 or o.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 then raise exception 'OP_PAYMENT_LOCAL_STATE';end if;
 if patch->'payment_online'='true'::jsonb then
  if not coalesce(method in ('PIX','ONLINE') and patch->>'payment_status'='paid'
   and amount=0 and patch->'collect_on_delivery'='false'::jsonb
   and patch->'payment_on_delivery'='false'::jsonb and patch->'provider_platform_payment_on_delivery'='false'::jsonb
   and not (patch ? 'change_for') and not (patch ? 'provider_platform_store_collection'),false)
  then raise exception 'OP_PAYMENT_ONLINE';end if;
 elsif channel not in (153,154,262,263,264) or method is distinct from (case when channel=153 then 'CASH' else 'card_on_delivery' end)
 or patch->>'payment_status' is distinct from 'pending'
 then raise exception 'OP_PAYMENT_OFFLINE';
 elsif o.receipt->>'logistics'='loja' then
  if amount<=0 or patch->'collect_on_delivery' is distinct from 'true'::jsonb
  or patch->'payment_on_delivery' is distinct from 'true'::jsonb or patch->'provider_platform_payment_on_delivery' is distinct from 'false'::jsonb
  or patch ? 'provider_platform_store_collection' then raise exception 'OP_PAYMENT_OWN';end if;
  if patch ? 'change_for' then
   if jsonb_typeof(patch->'change_for') is distinct from 'number' or channel<>153 then raise exception 'OP_PAYMENT_CHANGE';end if;
   change:=(patch->>'change_for')::numeric;
   if change<amount or change>10000000000 or change<>round(change,2) then raise exception 'OP_PAYMENT_CHANGE';end if;
  end if;
 elsif o.receipt->>'logistics'='marketplace' then
  if amount<>0 or patch->'collect_on_delivery' is distinct from 'false'::jsonb
  or patch->'payment_on_delivery' is distinct from 'false'::jsonb or patch->'provider_platform_payment_on_delivery' is distinct from 'true'::jsonb
  or jsonb_typeof(patch->'provider_platform_store_collection') is distinct from 'number'
  or (patch->>'provider_platform_store_collection')::numeric<=0 or patch ? 'change_for'
  then raise exception 'OP_PAYMENT_PLATFORM';end if;
 else raise exception 'OP_PAYMENT_MODE';end if;
 if coalesce(o.receipt->>'logistics','') not in ('loja','marketplace') then raise exception 'OP_PAYMENT_MODE';end if;
 r:=(o.receipt-keys)||patch;
 if p_connection is null then
  update pitacco_private.food99_operational_finance
 set operational_payment_patch=patch,operational_payment_verified_at=clock_timestamp() where order_id=o.id;
 else
  update pitacco_private.marketplace_99food_operational_finance_v2
 set operational_payment_patch=patch,operational_payment_verified_at=clock_timestamp() where order_id=o.id;
 end if;
 update public.orders set receipt=r where id=o.id returning * into saved;
 if saved.receipt is distinct from r or saved.gross is not null or saved.fees is not null
 or saved.status is distinct from o.status or saved.preparation_status is distinct from o.preparation_status
 or saved.created_at is distinct from o.created_at or saved.accepted_at is distinct from o.accepted_at
 then raise exception 'OP_PAYMENT_OPERATION_CHANGED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_operational_payment_verified',jsonb_build_object('accounting_authorized',false));
 return jsonb_build_object('status','verified');
end $function$
;
CREATE FUNCTION pitacco_private.food99_finalize_finance_common_v2(p_connection uuid,p_store uuid,p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 s constant uuid:=coalesce(p_store,'8732707e-e0e4-47af-b930-3e7d2d9042b9'::uuid);
 f record;
 o public.orders%rowtype; saved public.orders%rowtype;
 oid text; req uuid; dg text; ep bigint; k text;
 sub bigint; disc bigint; dd bigint; freight bigint; service bigint; sf bigint; total bigint; base bigint; g bigint;
 r jsonb; patch jsonb;
begin
 if jsonb_typeof(p) is distinct from 'object' or p->>'store_id' is distinct from s::text
 or p->'provider_status' is distinct from '600'::jsonb or p->'database_write_allowed' is distinct from 'false'::jsonb
 or p->'merchant_settlement_cents' is distinct from 'null'::jsonb
 or coalesce(p->>'provider_order_id','')!~'^[1-9][0-9]{0,18}$'
 or coalesce(p->>'event_digest','')!~'^[a-f0-9]{64}$'
 or coalesce(p->>'observed_epoch','')!~'^[0-9]{10}$'
 then raise exception 'FINAL_FINANCE_SCOPE';end if;
 oid:=p->>'provider_order_id';req:=(p->>'request_id')::uuid;dg:=p->>'event_digest';ep:=(p->>'observed_epoch')::bigint;
 if req is null or ep not between extract(epoch from clock_timestamp())-60 and extract(epoch from clock_timestamp())+5
 then raise exception 'FINAL_FINANCE_FRESHNESS';end if;
 foreach k in array array['subtotal_cents','discount_cents','delivery_discount_cents','base_cents','gross_cents'] loop
  if jsonb_typeof(p->k) is distinct from 'number' or coalesce(p->>k,'')!~'^[0-9]{1,13}$' or (p->>k)::numeric>1000000000000
  then raise exception 'FINAL_FINANCE_AMOUNT';end if;
 end loop;
 foreach k in array array['freight_cents','service_cents','store_freight_cents','customer_total_cents'] loop
  if p->k is distinct from 'null'::jsonb and (jsonb_typeof(p->k) is distinct from 'number'
    or coalesce(p->>k,'')!~'^[0-9]{1,13}$' or (p->>k)::numeric>1000000000000)
  then raise exception 'FINAL_FINANCE_AMOUNT';end if;
 end loop;
 sub:=(p->>'subtotal_cents')::bigint;disc:=(p->>'discount_cents')::bigint;dd:=(p->>'delivery_discount_cents')::bigint;
 freight:=(p->>'freight_cents')::bigint;service:=(p->>'service_cents')::bigint;sf:=(p->>'store_freight_cents')::bigint;total:=(p->>'customer_total_cents')::bigint;
 if sub<=0 or disc>sub then raise exception 'FINAL_FINANCE_PRODUCT';end if;
 perform pg_advisory_xact_lock(hashtextextended('99food-production:'||s::text||':'||oid,0));
 if p_connection is null then
  select * into f from pitacco_private.food99_operational_finance where store_id=s and provider_order_id=oid for update;
 else
  select * into f from pitacco_private.marketplace_99food_operational_finance_v2 where connection_id=p_connection and store_id=s and provider_order_id=oid for update;
 end if;
 if not found or f.request_id is distinct from req or f.event_digest is distinct from dg then raise exception 'FINAL_FINANCE_JOURNAL';end if;
 select * into strict o from public.orders where id=f.order_id for update;
 if o.store_id is distinct from s or o.request_id is distinct from req or o.source is distinct from '99food'
 or o.status is distinct from 'accepted' or o.preparation_status is distinct from 'completed'
 or o.receipt->>'environment' is distinct from 'production'
 or (p_connection is not null and (o.receipt->>'marketplace_connection_id' is distinct from p_connection::text
  or not pitacco_private.marketplace_99food_persisted_scope_v2(o.id,s)))
 or (p_connection is null and o.receipt?'marketplace_connection_id')
 or o.receipt->>'external_order_id' is distinct from oid or o.receipt->'provider_status' is distinct from '600'::jsonb
 or o.receipt->'provider_operational_payment_verified' is distinct from 'true'::jsonb
 or o.receipt->>'logistics' is distinct from p->>'mode'
 or not exists(select 1 from pitacco_private.food99_production_admissions a where a.order_id=o.id and a.store_id=s and a.request_id=req and a.event_digest=dg and a.provider_order_id=oid)
 then raise exception 'FINAL_FINANCE_COMPLETION';end if;
 patch:=jsonb_build_object('subtotal',round(sub::numeric/100,2),'discount',round(disc::numeric/100,2),
 'delivery_fee_discount',round(dd::numeric/100,2),'delivery_fee_customer',round(freight::numeric/100,2),
 'provider_service_fee',round(service::numeric/100,2),'provider_store_charged_delivery',round(sf::numeric/100,2),
 'total',round(total::numeric/100,2),'provider_settlement_unverified',true);
 if p->>'mode'='loja' then
  if total is null or freight is null or service is null or total<>sub-disc+freight+service
  then raise exception 'FINAL_FINANCE_OWN_TOTAL';end if;
  if o.receipt->'payment_online'='false'::jsonb and (
   o.receipt#>'{courier_collection,received}' is distinct from 'true'::jsonb
   or jsonb_typeof(o.receipt->'amount_to_collect') is distinct from 'number'
   or (o.receipt->>'amount_to_collect')::numeric*100 is distinct from total)
  then raise exception 'FINAL_FINANCE_COLLECTION';end if;
  if not coalesce(o.receipt->'payment_online'='false'::jsonb or
   (o.receipt->'payment_online'='true'::jsonb and o.receipt->>'payment_status'='paid'),false)
  then raise exception 'FINAL_FINANCE_PAYMENT';end if;
  base:=sub-disc;g:=total;
 elsif p->>'mode'='marketplace' then
  if sf is null then raise exception 'FINAL_FINANCE_NATIVE_FREIGHT';end if;
  base:=greatest(0,sub-disc-dd-sf);g:=base;
  patch:=patch||jsonb_build_object('provider_product_net',round((sub-disc)::numeric/100,2),
   'provider_gross_basis','product_net_after_customer_discount','provider_merchant_rule_basis',round(base::numeric/100,2),
   'provider_merchant_rule_basis_kind','products_minus_item_and_delivery_discounts_minus_store_freight',
   'provider_customer_total',round(total::numeric/100,2),'provider_customer_total_unknown',total is null);
 else raise exception 'FINAL_FINANCE_MODE';end if;
 if base is distinct from (p->>'base_cents')::bigint or g is distinct from (p->>'gross_cents')::bigint
 then raise exception 'FINAL_FINANCE_BASE_CONFLICT';end if;
 if f.state='verified' then
  if f.reconciliation_patch is distinct from patch then raise exception 'FINAL_FINANCE_ALREADY_VERIFIED_CONFLICT';end if;
  return jsonb_build_object('status','duplicate');
 end if;
 if f.state<>'unreconciled' or o.gross is not null or o.fees is not null or o.receipt->>'provider_finance_state' is distinct from 'unreconciled'
 then raise exception 'FINAL_FINANCE_LOCAL_STATE';end if;
 r:=o.receipt||patch||jsonb_build_object('provider_finance_state','verified');
 if pitacco_private.commission_product_base_by_source('99food',r) is distinct from base
 or (p->>'mode'='marketplace' and pitacco_private.food99_native_financial_basis(r) is distinct from base)
 then raise exception 'FINAL_FINANCE_LEGACY_BASIS';end if;
 if p_connection is null then
  update pitacco_private.food99_operational_finance set state='verified',reconciled_at=clock_timestamp(),reconciliation_patch=patch where order_id=o.id;
 else
  update pitacco_private.marketplace_99food_operational_finance_v2 set state='verified',reconciled_at=clock_timestamp(),reconciliation_patch=patch where order_id=o.id;
 end if;
 update public.orders set gross=round(g::numeric/100,2),fees=0,receipt=r where id=o.id returning * into saved;
 if saved.status is distinct from o.status or saved.preparation_status is distinct from o.preparation_status
 or saved.created_at is distinct from o.created_at or saved.accepted_at is distinct from o.accepted_at
 or saved.receipt is distinct from r or saved.gross is distinct from round(g::numeric/100,2) or saved.fees is distinct from 0::numeric
 then raise exception 'FINAL_FINANCE_OPERATION_CHANGED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(s,o.id,'99food_completed_financial_reconciled',jsonb_build_object('base_cents',base,'settlement_verified',false));
 return jsonb_build_object('status','verified');
end $function$
;

REVOKE ALL ON FUNCTION pitacco_private.food99_verify_payment_common_v2(uuid,uuid,jsonb) FROM public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION pitacco_private.food99_verify_operational_payment(p jsonb)
 RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $common$
 BEGIN RETURN pitacco_private.food99_verify_payment_common_v2(NULL,NULL,p); END $common$;
CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_verify_operational_payment_v2(p_connection uuid,p_store uuid,p jsonb)
 RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $common$
 BEGIN
 IF p_connection IS NULL OR p_store IS NULL THEN RAISE EXCEPTION 'OP_PAYMENT_SCOPE'; END IF;
 RETURN pitacco_private.food99_verify_payment_common_v2(p_connection,p_store,p);
 END $common$;

REVOKE ALL ON FUNCTION pitacco_private.food99_finalize_finance_common_v2(uuid,uuid,jsonb) FROM public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION pitacco_private.food99_finalize_completed_finance(p jsonb)
 RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $common$
 BEGIN RETURN pitacco_private.food99_finalize_finance_common_v2(NULL,NULL,p); END $common$;
CREATE OR REPLACE FUNCTION pitacco_private.marketplace_99food_finalize_completed_finance_v2(p_connection uuid,p_store uuid,p jsonb)
 RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $common$
 BEGIN
 IF p_connection IS NULL OR p_store IS NULL THEN RAISE EXCEPTION 'FINAL_FINANCE_SCOPE'; END IF;
 RETURN pitacco_private.food99_finalize_finance_common_v2(p_connection,p_store,p);
 END $common$;

DO $post$
BEGIN
 IF EXISTS(SELECT 1 FROM pg_temp.ml3bfin_before b LEFT JOIN pg_proc p ON p.oid=b.oid
 WHERE p.oid IS NULL OR p.proowner IS DISTINCT FROM b.proowner OR p.proacl IS DISTINCT FROM b.proacl
 OR (p.oid NOT IN (SELECT to_regprocedure(signature) FROM pg_temp.ml3bfin_hashes)
 AND p.oid NOT IN ('pitacco_private.marketplace_99food_verify_operational_payment_v2(uuid,uuid,jsonb)'::regprocedure,
 'pitacco_private.marketplace_99food_finalize_completed_finance_v2(uuid,uuid,jsonb)'::regprocedure)
 AND pg_get_functiondef(p.oid) IS DISTINCT FROM b.definition))
 THEN RAISE EXCEPTION 'UNEXPECTED_FUNCTION_CHANGE'; END IF;
 IF pitacco_private.marketplace_99food_runtime_registry_v2() IS DISTINCT FROM '[]'::jsonb
 OR has_function_privilege('anon','pitacco_private.marketplace_99food_payment_evidence_v2(jsonb)','EXECUTE')
 OR pitacco_private.marketplace_99food_payment_evidence_v2('{}'::jsonb)
 THEN RAISE EXCEPTION 'FINANCE_ISOLATION_FAILED'; END IF;
END $post$;
SELECT 'MULTILOJAS_3B_SHARED_FINANCE_REHEARSAL_OK' AS result;
