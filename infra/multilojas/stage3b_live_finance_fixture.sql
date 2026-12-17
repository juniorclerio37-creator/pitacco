-- CLONE ONLY; synthetic provider evidence, no provider calls.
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
do $operational$
declare a uuid:=gen_random_uuid(); manager uuid:=gen_random_uuid(); c uuid; o uuid; req uuid; ext text; other_store uuid:=gen_random_uuid();
 ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint; r jsonb; p jsonb; result jsonb; i integer;
begin
 insert into auth.users(id,email) values(manager,manager::text||'@example.invalid');
 insert into public.stores(id,name,delivery_mode,dispatch_mode,latitude,longitude) values(a,'Synthetic operational parity','propria','manual',-22.75,-43.43);
 insert into public.store_members(store_id,user_id,role) values(a,manager,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select a,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-7,x,manager
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 where v.revision=(select revision from public.pitacco_plan_catalog_signal where singleton) and x->>'code'='free';
 insert into pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled) values(a,'99food',true);
 for i in 1..3 loop
  insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
  values(a,'99food','production',(9000000000000000800+i)::text,i) returning id into c;
  perform pitacco_private.marketplace_99food_stage_verified_v2(a,c,'9000000000000000800','operational-fixture-'||i,(9000000000000000800+i)::text,'Brand '||i);
  update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
  insert into pitacco_private.marketplace_99food_runtime_v2(connection_id,admission_enabled,native_enabled,partner_enabled,cutover_at)
  values(c,true,true,true,now()-interval '1 minute');
  assert (select operational_admission_enabled from pitacco_private.marketplace_99food_runtime_v2 where connection_id=c);
  ext:=(9000000000000000900+i)::text;req:=gen_random_uuid();
  r:=jsonb_build_object('source','99food','environment','production','is_test',false,'test',false,'provider_sandbox',false,
   'provider_app_id','9000000000000000800','provider_shop_id',(9000000000000000800+i)::text,'provider_app_shop_id','operational-fixture-'||i,
   'external_order_id',ext,'display_number','99','external_order_number','99','logistics','marketplace','provider_status',100,
   'provider_operational_verified',true,'provider_finance_state','unreconciled','provider_payment_review',true,'provider_settlement_unverified',true,
   'payment_status','unknown','items','[{"name":"Fixture","quantity":1,"unit_price":39.90,"total":39.90,"modifiers":[]}]'::jsonb);
  -- Default capability is not authorization: verify each independent gate.
  begin
   perform pitacco_private.marketplace_99food_admit_operational_v2(c,other_store,req,repeat(i::text,64),ts,r);
   raise exception 'Cross-store operational admission succeeded';
  exception when raise_exception then if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;end;
  update pitacco_private.marketplace_99food_scope_v2 set enabled=false where connection_id=c;
  begin
   perform pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,repeat(i::text,64),ts,r);
   raise exception 'Disabled scope operational admission succeeded';
  exception when raise_exception then if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;end;
  update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
  update pitacco_private.marketplace_99food_runtime_v2 set admission_enabled=false where connection_id=c;
  begin
   perform pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,repeat(i::text,64),ts,r);
   raise exception 'Unreleased runtime operational admission succeeded';
  exception when raise_exception then if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;end;
  update pitacco_private.marketplace_99food_runtime_v2 set admission_enabled=true where connection_id=c;
  update pitacco_private.marketplace_intake_rollout_v2 set enabled=false where store_id=a and provider='99food';
  begin
   perform pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,repeat(i::text,64),ts,r);
   raise exception 'Disabled rollout operational admission succeeded';
  exception when raise_exception then if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;end;
  update pitacco_private.marketplace_intake_rollout_v2 set enabled=true where store_id=a and provider='99food';
  -- Emergency stop is tested only on the last account. The first two
  -- succeed with the default, without any explicit operational enable.
  if i=3 then
   update pitacco_private.marketplace_99food_runtime_v2 set operational_admission_enabled=false where connection_id=c;
   begin
    perform pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,repeat(i::text,64),ts,r);
    raise exception 'Disabled operational admission succeeded';
   exception when raise_exception then if sqlerrm<>'99FOOD_OPERATIONAL_DISABLED' then raise;end if;end;
   update pitacco_private.marketplace_99food_runtime_v2 set operational_admission_enabled=true where connection_id=c;
  end if;
  result:=pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,repeat(i::text,64),ts,r);
  assert result->>'status'='admitted';
  o:=(result->>'order_id')::uuid;
  assert (select gross is null and fees is null and receipt->>'marketplace_connection_id'=c::text from public.orders where id=o);
  assert pitacco_private.marketplace_99food_admit_operational_v2(c,a,req,repeat(i::text,64),ts,r)->>'status'='duplicate';
  assert (select pitacco_private.commission_product_base_by_source('99food',receipt) is null from public.orders where id=o);
  assert pitacco_private.marketplace_99food_claim_finance_v2(c,a,'reconciliation')->>'status'='empty';
  assert pitacco_private.marketplace_99food_claim_finance_v2(gen_random_uuid(),a,'payment')->>'status'='disabled';
  assert pitacco_private.marketplace_99food_claim_finance_v2(c,a,'payment')#>>'{admission,connection_id}'=c::text;
  assert pitacco_private.marketplace_99food_claim_finance_v2(c,a,'payment')->>'status'='empty';
  begin
   update public.orders set gross=42 where id=o;
   raise exception 'Unknown finance became invented gross';
  exception when check_violation then null;end;
  assert pitacco_private.marketplace_99food_record_partner_v2(c,a,ext,req,ts,140,200,ts)='advance';
  assert (select status='accepted' from public.orders where id=o);
  p:=jsonb_build_object('store_id',a,'provider_order_id',ext,'request_id',req,'event_digest',repeat(i::text,64),'observed_epoch',ts,'provider_status',200,
   'accounting_authorized',false,'database_write_allowed',false,'payment_patch',
   '{"provider_operational_payment_verified":true,"provider_payment_review":false,"payment":"PIX","payment_status":"paid","payment_online":true,"collect_on_delivery":false,"payment_on_delivery":false,"provider_platform_payment_on_delivery":false,"amount_to_collect":0,"provider_pay_channel":212}'::jsonb);
  -- Native offline payment must never ask a Pitacco courier to collect.
  if i in (2,3) then
   p:=jsonb_set(p,'{payment_patch}',jsonb_build_object(
    'provider_operational_payment_verified',true,'provider_payment_review',false,
    'payment',case when i=2 then 'CASH' else 'card_on_delivery' end,
    'payment_status','pending','payment_online',false,'collect_on_delivery',false,'payment_on_delivery',false,
    'provider_platform_payment_on_delivery',true,'provider_platform_store_collection',30,'amount_to_collect',0,
    'provider_pay_channel',case when i=2 then 153 else 154 end));
  end if;
  begin
   perform pitacco_private.marketplace_99food_verify_operational_payment_v2(gen_random_uuid(),a,p);
   raise exception 'Cross-account payment succeeded';
  exception when raise_exception then if sqlerrm<>'OP_PAYMENT_JOURNAL' then raise;end if;end;
  assert pitacco_private.marketplace_99food_verify_operational_payment_v2(c,a,p)->>'status'='verified';
  assert pitacco_private.marketplace_99food_verify_operational_payment_v2(c,a,p)->>'status'='duplicate';
  assert (select gross is null and fees is null and receipt->'provider_operational_payment_verified'='true'::jsonb and pitacco_private.courier_payment_details(receipt,gross)->>'state'=case when i=1 then 'paid' else 'no_collect' end from public.orders where id=o);
  assert (select pitacco_private.courier_payment_details(receipt||jsonb_build_object('external_order_id','1'),gross)->>'state'='unknown' from public.orders where id=o);
  assert (select pitacco_private.food99_native_completion_eligible(id,store_id,request_id,receipt) from public.orders where id=o);
  assert pitacco_private.marketplace_99food_complete_native_v2(c,a,ext,req,ts,ts)='advance';
  assert (select preparation_status='completed' and gross is null and fees is null from public.orders where id=o);
  assert pitacco_private.marketplace_99food_claim_finance_v2(c,a,'reconciliation')#>>'{admission,request_id}'=req::text;
  assert pitacco_private.marketplace_99food_claim_finance_v2(c,a,'reconciliation')->>'status'='empty';
  p:=jsonb_build_object('store_id',a,'provider_order_id',ext,'request_id',req,'event_digest',repeat(i::text,64),'observed_epoch',ts,'provider_status',600,
   'database_write_allowed',false,'merchant_settlement_cents',null,'mode','marketplace','subtotal_cents',3990,'discount_cents',1995,'delivery_discount_cents',499,
   'freight_cents',0,'service_cents',110,'store_freight_cents',499,'customer_total_cents',null,'base_cents',997,'gross_cents',997);
  begin
   perform pitacco_private.marketplace_99food_finalize_completed_finance_v2(c,a,p||'{"base_cents":998}'::jsonb);
   raise exception 'Incorrect finance base accepted';
  exception when raise_exception then if sqlerrm<>'FINAL_FINANCE_BASE_CONFLICT' then raise;end if;end;
  assert pitacco_private.marketplace_99food_finalize_completed_finance_v2(c,a,p)->>'status'='verified';
  assert pitacco_private.marketplace_99food_finalize_completed_finance_v2(c,a,p)->>'status'='duplicate';
  assert (select gross=9.97 and fees=0 and receipt->>'provider_finance_state'='verified' and pitacco_private.commission_product_base_by_source('99food',receipt)=997 from public.orders where id=o);
  assert not exists(select 1 from public.deliveries where order_id=o);
  raise notice 'CONTA_%_PAGAMENTO_PARCEIRO_E_FINANCEIRO_OK',i;
 end loop;
 assert (select count(*)=3 from pitacco_private.marketplace_99food_operational_finance_v2 where store_id=a and state='verified');
 assert not has_table_privilege('authenticated','pitacco_private.marketplace_99food_operational_finance_v2','SELECT');
 assert not has_function_privilege('authenticated','pitacco_private.marketplace_99food_verify_operational_payment_v2(uuid,uuid,jsonb)','EXECUTE');
end $operational$;
set constraints all immediate;

SELECT 'THREE_NATIVE_FINANCE_SCENARIOS_OK' AS result;
