-- Admission reserves the ledger identity before inserting its order.
set constraints pitacco_private.marketplace_99food_operational_finance_v2_order_id_fkey deferred;

-- Full-schema rehearsal: physical custody and canonical payment, two
-- marketplace accounts assigned to one shared courier. No network calls.
do $own_operational_multilojas$
declare
 a uuid:=gen_random_uuid(); manager uuid:=gen_random_uuid(); actor uuid:=gen_random_uuid(); courier uuid:=gen_random_uuid();
 c uuid; other_c uuid; o uuid; d uuid; q uuid; j uuid; i integer; p jsonb; result jsonb; saved_receipt jsonb;
 ext text; r jsonb; brand uuid;
 ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint;
begin
 insert into auth.users(id,email) values(actor,actor::text||'@example.invalid'),(manager,manager::text||'@example.invalid');
 insert into public.stores(id,name,delivery_mode,dispatch_mode,latitude,longitude) values(a,'Synthetic operational own PIN','propria','manual',-22.75,-43.43);
 insert into public.store_members(store_id,user_id,role) values(a,manager,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select a,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-7,x,manager
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 where v.revision=(select revision from public.pitacco_plan_catalog_signal where singleton) and x->>'code'='free';
 insert into pitacco_private.marketplace_intake_rollout_v2(store_id,provider,enabled) values(a,'99food',true);
 insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values(courier,actor,'Fixture courier','propria',a,true,true);
 for i in 1..2 loop
  insert into pitacco_private.marketplace_connections_v2(store_id,provider,environment,external_shop_id,slot)
  values(a,'99food','production',(9000000000000000300+i)::text,i) returning id into c;
  brand:=pitacco_private.marketplace_99food_stage_verified_v2(a,c,'9000000000000000300','late-fixture-'||i,(9000000000000000300+i)::text,'Marca '||i);
  update pitacco_private.marketplace_99food_scope_v2 set enabled=true where connection_id=c;
  insert into pitacco_private.marketplace_99food_runtime_v2(connection_id,admission_enabled,actions_enabled,delivery_enabled,own_logistics_enabled,operational_admission_enabled,cutover_at)
  values(c,true,true,true,true,true,now()-interval '1 minute');
  ext:=(9000000000000000400+i)::text;q:=gen_random_uuid();o:=gen_random_uuid();d:=gen_random_uuid();
  r:=jsonb_build_object('source','99food','environment','production','is_test',false,'test',false,'provider_sandbox',false,
   'provider_app_id','9000000000000000300','provider_shop_id',(9000000000000000300+i)::text,'provider_app_shop_id','late-fixture-'||i,
   'external_order_id',ext,'display_number','99','logistics','loja','provider_status',400,'payment','CASH','payment_status','pending',
   'payment_on_delivery',true,'collect_on_delivery',true,'amount_to_collect',25,'subtotal',25,'discount',0,'total',25,
   'items','[{"name":"Fixture","quantity":1,"unit_price":25,"total":25,"modifiers":[]}]'::jsonb);
  r:=(r-array['payment','payment_on_delivery','collect_on_delivery','amount_to_collect','subtotal','discount','total'])||
   jsonb_build_object('provider_status',200,'external_order_number','99','provider_operational_verified',true,'provider_finance_state','unreconciled',
    'provider_payment_review',true,'provider_settlement_unverified',true,'payment_status','unknown',
    'provider_recovery_observed_epoch',ts,'address','Fixture',
    'provider_dispatch',jsonb_build_object('latitude',-22.74,'longitude',-43.42));
  result:=pitacco_private.marketplace_99food_admit_operational_v2(c,a,q,repeat((i+5)::text,64),ts,r);
  assert result->>'status'='admitted';
  o:=(result->>'order_id')::uuid;
  assert (select status='accepted' and gross is null and fees is null from public.orders where id=o);
  update public.orders set preparation_status='ready',receipt=receipt||'{"provider_status":400}'::jsonb where id=o;
  assert (select pitacco_private.courier_payment_details(receipt,gross)->>'state'='unknown' from public.orders where id=o);
  p:=jsonb_build_object('store_id',a,'provider_order_id',ext,'request_id',q,'event_digest',repeat((i+5)::text,64),'observed_epoch',ts,'provider_status',400,
   'accounting_authorized',false,'database_write_allowed',false,'payment_patch',
   case when i=1 then '{"provider_operational_payment_verified":true,"provider_payment_review":false,"payment":"CASH","payment_status":"pending","payment_online":false,"collect_on_delivery":true,"payment_on_delivery":true,"provider_platform_payment_on_delivery":false,"amount_to_collect":25,"provider_pay_channel":153,"change_for":50}'::jsonb
   else '{"provider_operational_payment_verified":true,"provider_payment_review":false,"payment":"PIX","payment_status":"paid","payment_online":true,"collect_on_delivery":false,"payment_on_delivery":false,"provider_platform_payment_on_delivery":false,"amount_to_collect":0,"provider_pay_channel":212}'::jsonb end);
  assert pitacco_private.marketplace_99food_verify_operational_payment_v2(c,a,p)->>'status'='verified';
  select receipt into saved_receipt from public.orders where id=o;
  assert pitacco_private.courier_payment_details(saved_receipt,null)->>'state'=case when i=1 then 'collect' else 'paid' end;
  assert pitacco_private.courier_payment_details(saved_receipt||'{"amount_to_collect":999}'::jsonb,null)->>'state'='unknown';
  assert (select gross is null and fees is null from public.orders where id=o);
  -- Missing deadline must not block shared automatic allocation; preserve
  -- the official deadline when present, otherwise use creation +35 minutes.
  if i=2 then
   update public.orders set receipt=receipt||jsonb_build_object('delivery_eta',jsonb_build_object('latest_at',now()+interval '45 minutes')) where id=o;
  end if;
  insert into public.deliveries(id,store_id,order_id,customer_name,address,status,source,logistics_provider,requires_delivery_code,latitude,longitude)
  values(d,a,o,'Fixture','Fixture','pendente','99food','loja',true,-22.74,-43.42);
  assert (select dv.deliver_by=case when i=1 then ord.created_at+interval '35 minutes' else now()+interval '45 minutes' end
    from public.deliveries dv join public.orders ord on ord.id=dv.order_id where dv.id=d);
  update public.deliveries set updated_at=clock_timestamp() where id=d;
  assert (select dv.deliver_by=case when i=1 then ord.created_at+interval '35 minutes' else now()+interval '45 minutes' end
    from public.deliveries dv join public.orders ord on ord.id=dv.order_id where dv.id=d);
  begin
   update public.deliveries set courier_id=courier,status='atribuida' where id=d;
   raise exception 'Assignment without Ready unexpectedly passed';
  exception when check_violation then null;end;
  insert into pitacco_private.food99_production_actions(store_id,order_id,action,actor_id,state,provider_errno,provider_status,acknowledged_at,committed_at)
  values(a,o,'ready',manager,'committed',0,400,now(),now());
  update public.deliveries set courier_id=courier,status='atribuida' where id=d;
  update public.deliveries set status='aceita' where id=d;
  update public.deliveries set status='retirada',collected_at=now()-interval '5 minutes',arrived_at=now()-interval '1 minute' where id=d;
  assert not pitacco_private.food99_prod_ready_departed(d,actor);
  insert into public.operation_audit(store_id,order_id,actor,action,details)
  values(a,o,actor,'courier_departed_single',jsonb_build_object('delivery',d,'courier',courier));
  assert pitacco_private.food99_prod_ready_departed(d,actor);
  if i=1 then
   assert pitacco_private.marketplace_99food_own_reserve_v2(d,actor,c,a,'verify_code',400) is null;
   update public.orders set receipt=receipt||jsonb_build_object('courier_collection',jsonb_build_object('received',true,'courier_id',courier,'amount',25,'method','CASH','received_at',now(),'confirmation','declared_by_courier')) where id=o;
  else
   -- Adding the official deadline changed the persisted receipt. The
   -- historical snapshot must still fail the exact-receipt payment guard.
   assert not pitacco_private.marketplace_99food_payment_ready_v2(saved_receipt,null,courier),'stale receipt rejected after ETA update';
   select receipt into saved_receipt from public.orders where id=o;
   assert not pitacco_private.marketplace_99food_payment_ready_v2(saved_receipt||jsonb_build_object('courier_collection',jsonb_build_object('received',true,'courier_id',courier)),null,courier),'invented collection rejected';
   assert pitacco_private.marketplace_99food_payment_ready_v2(saved_receipt,null,courier),'current persisted prepaid receipt accepted';
  end if;
  assert pitacco_private.marketplace_99food_own_reserve_v2(d,manager,c,a,'verify_code',400) is null;
  j:=pitacco_private.marketplace_99food_own_reserve_v2(d,actor,c,a,'verify_code',400);
  assert j is not null;
  assert pitacco_private.marketplace_99food_own_can_send_v2(j,d,actor,c,a,'verify_code',400);
  assert not pitacco_private.marketplace_99food_own_record_v2(j,gen_random_uuid(),a,'acknowledged',0);
  assert pitacco_private.marketplace_99food_own_record_v2(j,c,a,'acknowledged',0);
  assert not pitacco_private.marketplace_99food_own_commit_v2(j,d,actor,gen_random_uuid(),a,600,ts,true);
  assert pitacco_private.marketplace_99food_own_commit_v2(j,d,actor,c,a,600,ts,true);
  assert (select status='entregue' and delivery_code_verified_at is not null from public.deliveries where id=d);
  assert pitacco_private.marketplace_99food_own_commit_v2(j,d,actor,c,a,600,ts,true);
  assert (select count(*)=1 from public.operation_audit where order_id=o and action='99food_production_code_verified');
  assert (select gross is null and fees is null and pitacco_private.commission_product_base_by_source('99food',receipt) is null from public.orders where id=o);
  p:=jsonb_build_object('store_id',a,'provider_order_id',ext,'request_id',q,'event_digest',repeat((i+5)::text,64),'observed_epoch',ts,'provider_status',600,
   'database_write_allowed',false,'merchant_settlement_cents',null,'mode','loja','subtotal_cents',2500,'discount_cents',0,'delivery_discount_cents',0,
   'freight_cents',0,'service_cents',0,'store_freight_cents',0,'customer_total_cents',2500,'base_cents',2500,'gross_cents',2500);
  assert pitacco_private.marketplace_99food_finalize_completed_finance_v2(c,a,p)->>'status'='verified';
  assert pitacco_private.marketplace_99food_finalize_completed_finance_v2(c,a,p)->>'status'='duplicate';
  assert (select gross=25 and fees=0 and receipt->>'provider_finance_state'='verified' from public.orders where id=o);
 end loop;
 assert (select count(*)=2 from public.deliveries where store_id=a and courier_id=courier and status='entregue');
end $own_operational_multilojas$;

set constraints all immediate;
