-- Rollback-only live rehearsal. No order, delivery or provider mutations.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL lock_timeout='2s';
SET LOCAL statement_timeout='20s';
CREATE TEMP TABLE op_payment_baseline ON COMMIT DROP AS
SELECT id,pitacco_private.courier_payment_details(receipt,gross) AS payment
FROM public.orders
WHERE receipt->>'provider_finance_state' IS DISTINCT FROM 'unreconciled'
ORDER BY created_at DESC LIMIT 200;

DO $patch$
DECLARE
 d text;
 old constant text:='if r->>''source''=''99food'' and r->>''environment''=''production'' and r->>''provider_finance_state''=''unreconciled'' then';
 replacement constant text:=$replacement$
 if r->>'source'='99food' and r->>'environment'='production' and r->>'provider_finance_state'='unreconciled' then
  -- Only the independently verified operational payment may be used.
  -- Do not use total, commission, payment aliases or estimated amounts.
  if r->'provider_operational_payment_verified'='true'::jsonb
   and r->'provider_payment_review'='false'::jsonb
   and r->>'logistics' in ('loja','marketplace')
   and r->'is_test'='false'::jsonb and r->'test'='false'::jsonb and r->'provider_sandbox'='false'::jsonb
   and r->>'provider_app_id'='5764607618813790295'
   and r->>'provider_shop_id'='5764608224175853542'
   and r->>'provider_app_shop_id'='8732707e-e0e4-47af-b930-3e7d2d9042b9'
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
$replacement$;
BEGIN
 SELECT pg_get_functiondef('pitacco_private.courier_payment_details(jsonb,numeric)'::regprocedure) INTO STRICT d;
 IF strpos(d,'99FOOD_UNRECONCILED_PAYMENT_GUARD_V1')=0 OR
 (length(d)-length(replace(d,old,'')))/length(old)<>1 OR
 strpos(d,'Only the independently verified operational payment')>0
 THEN RAISE EXCEPTION 'OP_PAYMENT_GUARD_CONTRACT_CHANGED';END IF;
 EXECUTE replace(d,old,replacement);
END $patch$;

DO $test$
DECLARE
 r jsonb:='{"source":"99food","environment":"production","logistics":"loja","provider_finance_state":"unreconciled","provider_app_id":"5764607618813790295","provider_shop_id":"5764608224175853542","provider_app_shop_id":"8732707e-e0e4-47af-b930-3e7d2d9042b9","is_test":false,"test":false,"provider_sandbox":false}'::jsonb;
 cash jsonb; online jsonb; native jsonb; received jsonb; v jsonb;
 courier constant uuid:='a1234567-1234-1234-1234-123456789abc';
BEGIN
 cash:=r||'{"provider_operational_payment_verified":true,"provider_payment_review":false,"payment":"CASH","payment_online":false,"payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"provider_platform_payment_on_delivery":false,"provider_pay_channel":153,"amount_to_collect":30.04,"change_for":50}'::jsonb;
 online:=r||'{"provider_operational_payment_verified":true,"provider_payment_review":false,"payment":"PIX","payment_online":true,"payment_status":"paid","payment_on_delivery":false,"collect_on_delivery":false,"provider_platform_payment_on_delivery":false,"provider_pay_channel":212,"amount_to_collect":0}'::jsonb;
 native:=(cash-'change_for')||'{"logistics":"marketplace","amount_to_collect":0,"payment_on_delivery":false,"collect_on_delivery":false,"provider_platform_payment_on_delivery":true,"provider_platform_store_collection":30.04}'::jsonb;
 received:=cash||jsonb_build_object('courier_collection',jsonb_build_object('received',true,'courier_id',courier,'received_at',clock_timestamp(),'amount',30.04,'confirmation','declared_by_courier'));
 v:=pitacco_private.courier_payment_details(cash,NULL);
 IF v->>'state' IS DISTINCT FROM 'collect' OR (v->>'amount')::numeric IS DISTINCT FROM 30.04 OR (v->>'change_due')::numeric IS DISTINCT FROM 19.96
 OR pitacco_private.food99_prod_payment_ready(cash,NULL,courier) THEN RAISE EXCEPTION 'OP_PAYMENT_CASH';END IF;
 IF NOT pitacco_private.food99_prod_payment_ready(received,NULL,courier)
 OR pitacco_private.food99_prod_payment_ready(received,NULL,gen_random_uuid())
 OR NOT pitacco_private.food99_prod_payment_ready(online,NULL,courier)
 THEN RAISE EXCEPTION 'OP_PAYMENT_PIN_GATE';END IF;
 IF pitacco_private.courier_payment_details(native,NULL)->>'state' IS DISTINCT FROM 'no_collect'
 OR pitacco_private.courier_payment_details(native,NULL)->'amount' IS DISTINCT FROM 'null'::jsonb
 THEN RAISE EXCEPTION 'OP_PAYMENT_NATIVE';END IF;
 FOR v IN SELECT pitacco_private.courier_payment_details(x,999) FROM unnest(ARRAY[
  r, cash||'{"provider_operational_payment_verified":false}'::jsonb,
  cash||'{"provider_payment_review":true}'::jsonb,
  cash||'{"amount_to_collect":null}'::jsonb,
  cash||'{"change_for":10}'::jsonb,
  online||'{"amount_to_collect":10}'::jsonb,
  cash||'{"provider_app_shop_id":"other"}'::jsonb]) x
 LOOP
  IF v->>'state' IS DISTINCT FROM 'unknown' OR v->'amount' IS DISTINCT FROM 'null'::jsonb
  THEN RAISE EXCEPTION 'OP_PAYMENT_UNKNOWN_NOT_BLOCKED';END IF;
 END LOOP;
 IF pitacco_private.commission_product_base_by_source('99food',cash) IS NOT NULL
 OR pitacco_private.commission_product_base_by_source('99food',online) IS NOT NULL
 THEN RAISE EXCEPTION 'OP_PAYMENT_EARLY_COMMISSION';END IF;
 IF EXISTS(SELECT 1 FROM pg_temp.op_payment_baseline b JOIN public.orders o ON o.id=b.id
 WHERE pitacco_private.courier_payment_details(o.receipt,o.gross) IS DISTINCT FROM b.payment)
 THEN RAISE EXCEPTION 'OP_PAYMENT_LEGACY_REGRESSION';END IF;
END $test$;
SELECT 'OPERATIONAL_PAYMENT_ROLLBACK_TEST '||jsonb_build_object(
 'own_cash',true,'online_no_collection',true,'native_no_own_collection',true,
 'pin_payment_guard_preserved',true,'early_commission_blocked',true,
 'existing_payments_unchanged',(SELECT count(*) FROM pg_temp.op_payment_baseline))::text;
ROLLBACK;

BEGIN READ ONLY;
SELECT 'REMAINING_CONTRACT '||jsonb_build_object('function',n.nspname||'.'||p.proname,'definition',pg_get_functiondef(p.oid))::text
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE p.prokind='f' AND ((n.nspname='public' AND p.proname='pitacco_driver_confirm_payment')
 OR (n.nspname='pitacco_private' AND p.proname IN ('food99_production_reconcile_cancel','guard_own_delivery_cod','food99_prod_own_eligible')))
ORDER BY n.nspname,p.proname;
ROLLBACK;
SELECT 'OPERATIONAL_PAYMENT_REHEARSAL_OK';
