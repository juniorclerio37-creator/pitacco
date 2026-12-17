-- CLONE ONLY. Test the current production action / delivery completion flow
-- with scoped admissions and synthetic provider proofs. No provider calls.
DO $pre$
BEGIN
 IF current_setting('pitacco.multilojas_rehearsal',true) IS DISTINCT FROM 'isolated'
 OR EXISTS(SELECT 1 FROM public.orders) OR EXISTS(SELECT 1 FROM pitacco_private.marketplace_connections_v2)
 THEN RAISE EXCEPTION 'EMPTY_ISOLATED_CLONE_REQUIRED'; END IF;
END $pre$;
SET LOCAL plpgsql.check_asserts=on;
ALTER TABLE pitacco_private.marketplace_intake_rollout_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_scope_v2 DROP CONSTRAINT multilojas_stage2_hold;
ALTER TABLE pitacco_private.marketplace_99food_runtime_v2 DROP CONSTRAINT multilojas_stage2_hold;
DO $test$
DECLARE
 a uuid:=gen_random_uuid(); manager uuid:=gen_random_uuid(); actor uuid:=gen_random_uuid();
 courier uuid:=gen_random_uuid(); c uuid; o uuid; d uuid; q uuid; j uuid;
 req uuid; ext text; dg text; ts bigint; i integer; r jsonb; p jsonb; patch jsonb; result jsonb;
BEGIN
 INSERT INTO auth.users(id,email) VALUES(actor,actor::text||'@example.invalid'),(manager,manager::text||'@example.invalid');
 INSERT INTO public.stores(id,name,delivery_mode,dispatch_mode,latitude,longitude)
 VALUES(a,'Synthetic own payment and completion','propria','manual',-22.75,-43.43);
 INSERT INTO public.store_members(store_id,user_id,role) VALUES(a,manager,'gestor');
 INSERT INTO pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 SELECT a,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-7,x,manager
 FROM pitacco_private.plan_catalog_versions v CROSS JOIN LATERAL jsonb_array_elements(v.plans) x
 WHERE v.revision=(select revision from public.pitacco_plan_catalog_signal where singleton) AND x->>'code'='free';
 INSERT INTO pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled) VALUES(a,'99food',true);
 INSERT INTO public.couriers(id,user_id,name,fleet_type,store_id,active,available)
 VALUES(courier,actor,'Fixture courier','propria',a,true,true);
 FOR i IN 1..3 LOOP
  ts:=floor(extract(epoch from clock_timestamp()))::bigint;
  INSERT INTO pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
  VALUES(a,'99food','production',(9000000000000012000+i)::text,i) RETURNING id INTO c;
  PERFORM pitacco_private.marketplace_99food_stage_verified_v2(a,c,'9000000000000012000','own-pay-fixture-'||i,(9000000000000012000+i)::text,'Marca '||i);
  UPDATE pitacco_private.marketplace_99food_scope_v2 SET enabled=true WHERE connection_id=c;
  INSERT INTO pitacco_private.marketplace_99food_runtime_v2(connection_id,admission_enabled,actions_enabled,delivery_enabled,own_logistics_enabled,cutover_at)
  VALUES(c,true,true,true,true,now()-interval '1 minute');
  ext:=(9000000000000013000+i)::text; req:=gen_random_uuid();
  dg:=md5('own-pay-event:'||req::text)||md5('own-pay-proof:'||req::text);
  r:=jsonb_build_object('source','99food','environment','production','is_test',false,'test',false,'provider_sandbox',false,
   'provider_app_id','9000000000000012000','provider_shop_id',(9000000000000012000+i)::text,'provider_app_shop_id','own-pay-fixture-'||i,
   'external_order_id',ext,'display_number','99','external_order_number','99','logistics','loja','provider_status',200,
   'provider_recovery_observed_epoch',ts,'provider_operational_verified',true,'provider_finance_state','unreconciled',
   'provider_payment_review',true,'provider_settlement_unverified',true,'payment_status','unknown',
   'customer','Cliente fictício','address','Endereço fictício','provider_dispatch','{"latitude":-22.74,"longitude":-43.42}'::jsonb,
   'items','[{"name":"Fixture","quantity":1,"unit_price":25,"total":25,"modifiers":[]}]'::jsonb);
  result:=pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,dg,ts,r);
  ASSERT result->>'status'='admitted';
  o:=(result->>'order_id')::uuid;
  ASSERT (SELECT pitacco_private.courier_payment_details(receipt,gross)->>'state'='unknown' FROM public.orders WHERE id=o);
  patch:=jsonb_build_object('provider_operational_payment_verified',true,'provider_payment_review',false,
   'payment',case i when 1 then 'CASH' when 2 then 'PIX' else 'card_on_delivery' end,
   'payment_status',case when i=2 then 'paid' else 'pending' end,'payment_online',i=2,
   'collect_on_delivery',i<>2,'payment_on_delivery',i<>2,'provider_platform_payment_on_delivery',false,
   'amount_to_collect',case when i=2 then 0 else 25 end,
   'provider_pay_channel',case i when 1 then 153 when 2 then 212 else 154 end);
  IF i=1 THEN patch:=patch||'{"change_for":50}'::jsonb; END IF;
  p:=jsonb_build_object('store_id',a,'provider_order_id',ext,'request_id',req,'event_digest',dg,'observed_epoch',ts,
   'provider_status',200,'accounting_authorized',false,'database_write_allowed',false,'payment_patch',patch);
  ASSERT pitacco_private.marketplace_99food_verify_operational_payment_v2(c,a,p)->>'status'='verified';
  ASSERT (SELECT gross IS NULL AND fees IS NULL AND pitacco_private.courier_payment_details(receipt,gross)->>'state'=
   case when i=2 then 'paid' else 'collect' end FROM public.orders WHERE id=o);
  IF i=1 THEN
   ASSERT (SELECT pitacco_private.courier_payment_details(receipt,gross)->>'change_due'='25' FROM public.orders WHERE id=o);
  END IF;
  ASSERT pitacco_private.food99_production_enqueue(o,manager,'ready')->>'status'='queued';
  SELECT id INTO STRICT q FROM pitacco_private.food99_production_actions WHERE order_id=o AND action='ready';
  ASSERT pitacco_private.food99_production_reserve(q);
  ASSERT pitacco_private.food99_production_can_send(q,true);
  ASSERT pitacco_private.food99_production_record(q,'acknowledged',0);
  ASSERT pitacco_private.food99_production_commit_preparation(q,400);
  SELECT id INTO STRICT d FROM public.deliveries WHERE order_id=o AND store_id=a AND source='99food' AND logistics_provider='loja';
  ASSERT (SELECT status='pendente' AND requires_delivery_code AND deliver_by IS NOT NULL FROM public.deliveries WHERE id=d);
  IF i=3 THEN
   -- Official 600 can close an unassigned delivery, but must not invent
   -- a local PIN or mark offline payment as collected.
   ASSERT pitacco_private.marketplace_99food_reconcile_external_completion_v2(gen_random_uuid(),a,d,ext,600,ts)='review';
   ASSERT pitacco_private.marketplace_99food_reconcile_external_completion_v2(c,a,d,ext,600,ts)='completed';
   ASSERT (SELECT status='entregue' AND delivery_code_verified_at IS NULL AND courier_id IS NULL FROM public.deliveries WHERE id=d);
   ASSERT (SELECT receipt->'provider_completion_payment_review'='true'::jsonb AND NOT (receipt?'courier_collection')
    AND gross IS NULL AND fees IS NULL FROM public.orders WHERE id=o);
   ASSERT pitacco_private.food99_prod_has_external_completion(d,a,o,NULL);
  ELSE
   -- Local synthetic custody facts, no live courier app or official POST.
   UPDATE public.deliveries SET courier_id=courier,status='atribuida' WHERE id=d;
   UPDATE public.deliveries SET status='aceita' WHERE id=d;
   UPDATE public.deliveries SET status='retirada',collected_at=now()-interval '5 minutes',arrived_at=now()-interval '1 minute' WHERE id=d;
   INSERT INTO public.operation_audit(store_id,order_id,actor,action,details)
   VALUES(a,o,actor,'courier_departed_single',jsonb_build_object('delivery',d,'courier',courier));
   ASSERT pitacco_private.food99_prod_ready_departed(d,actor);
   IF i=1 THEN
    ASSERT pitacco_private.marketplace_99food_own_reserve_v2(d,actor,c,a,'verify_code',400) IS NULL;
    UPDATE public.orders SET receipt=receipt||jsonb_build_object('courier_collection',jsonb_build_object(
     'received',true,'courier_id',courier,'amount',25,'method','CASH','received_at',now(),'confirmation','declared_by_courier')) WHERE id=o;
   END IF;
   ASSERT (SELECT pitacco_private.food99_prod_payment_ready(receipt,gross,courier) FROM public.orders WHERE id=o);
   ASSERT pitacco_private.marketplace_99food_own_reserve_v2(d,manager,c,a,'verify_code',400) IS NULL;
   j:=pitacco_private.marketplace_99food_own_reserve_v2(d,actor,c,a,'verify_code',400);
   ASSERT j IS NOT NULL;
   ASSERT pitacco_private.marketplace_99food_own_can_send_v2(j,d,actor,c,a,'verify_code',400);
   ASSERT NOT pitacco_private.marketplace_99food_own_record_v2(j,gen_random_uuid(),a,'acknowledged',0);
   ASSERT pitacco_private.marketplace_99food_own_record_v2(j,c,a,'acknowledged',0);
   ASSERT NOT pitacco_private.marketplace_99food_own_commit_v2(j,d,actor,gen_random_uuid(),a,600,ts,true);
   ASSERT pitacco_private.marketplace_99food_own_commit_v2(j,d,actor,c,a,600,ts,true);
   ASSERT (SELECT status='entregue' AND delivery_code_verified_at IS NOT NULL FROM public.deliveries WHERE id=d);
   ASSERT pitacco_private.marketplace_99food_own_commit_v2(j,d,actor,c,a,600,ts,true);
   ASSERT (SELECT count(*)=1 FROM public.operation_audit WHERE order_id=o AND action='99food_production_code_verified');
  END IF;
  p:=jsonb_build_object('store_id',a,'provider_order_id',ext,'request_id',req,'event_digest',dg,'observed_epoch',ts,
   'provider_status',600,'database_write_allowed',false,'merchant_settlement_cents',null,'mode','loja',
   'subtotal_cents',2500,'discount_cents',0,'delivery_discount_cents',0,'freight_cents',0,'service_cents',0,
   'store_freight_cents',0,'customer_total_cents',2500,'base_cents',2500,'gross_cents',2500);
  IF i=3 THEN
   BEGIN
    PERFORM pitacco_private.marketplace_99food_finalize_completed_finance_v2(c,a,p);
    RAISE EXCEPTION 'Unconfirmed collection reconciled';
   EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'FINAL_FINANCE_COLLECTION' THEN RAISE; END IF; END;
  ELSE
   ASSERT pitacco_private.marketplace_99food_finalize_completed_finance_v2(c,a,p)->>'status'='verified';
   ASSERT pitacco_private.marketplace_99food_finalize_completed_finance_v2(c,a,p)->>'status'='duplicate';
   ASSERT (SELECT gross=25 AND fees=0 AND receipt->>'provider_finance_state'='verified' FROM public.orders WHERE id=o);
  END IF;
  RAISE NOTICE 'CONTA_%_ENTREGA_PROPRIA_E_FINANCEIRO_OK',i;
 END LOOP;
 ASSERT (SELECT count(*)=3 FROM public.deliveries WHERE store_id=a AND status='entregue');
 ASSERT (SELECT count(*)=2 FROM pitacco_private.marketplace_99food_operational_finance_v2 WHERE store_id=a AND state='verified');
 ASSERT (SELECT count(*)=1 FROM pitacco_private.marketplace_99food_operational_finance_v2 WHERE store_id=a AND state='unreconciled');
END $test$;
SET CONSTRAINTS ALL IMMEDIATE;
SELECT 'THREE_OWN_COMPLETION_SCENARIOS_OK' AS result;
