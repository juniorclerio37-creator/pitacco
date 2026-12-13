-- Disposable CI fixture only. Never run against the real production database.
begin;
do $test$
declare
 s uuid:='8732707e-e0e4-47af-b930-3e7d2d9042b9';
 u uuid:=gen_random_uuid(); q uuid:=gen_random_uuid(); other uuid:=gen_random_uuid();
 ts bigint:=floor(extract(epoch from clock_timestamp()))::bigint;
 rev text; terms jsonb; v jsonb; o uuid; partner uuid; pickup uuid; action_id uuid; auto_order uuid;
 r jsonb:='{"source":"99food","environment":"production","is_test":false,"test":false,"provider_sandbox":false,"provider_app_id":"5764607618813790295","provider_shop_id":"5764608224175853542","provider_app_shop_id":"8732707e-e0e4-47af-b930-3e7d2d9042b9","external_order_id":"9000000000000000001","display_number":"12","external_order_number":"12","provider_status":100,"logistics":"loja","customer":"Cliente sintético","address":"Endereço sintético","provider_dispatch":{"latitude":-22.74,"longitude":-43.42},"items":[{"name":"Item","quantity":2,"unit_price":14,"total":30,"modifiers":[{"name":"Complemento","quantity":1,"unit_price":1,"total":2,"modifiers":[]}]}],"subtotal":30,"discount":0,"delivery_fee_customer":3,"provider_service_fee":1.5,"total":34.5,"payment":"CASH","payment_status":"pending","payment_on_delivery":true,"collect_on_delivery":true,"amount_to_collect":34.5,"change_for":50,"provider_payment_review":false,"provider_settlement_unverified":true}'::jsonb;
begin
 assert not has_function_privilege('anon','pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb)','EXECUTE');
 assert not has_function_privilege('authenticated','pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb)','EXECUTE');
 assert not has_function_privilege('service_role','pitacco_private.food99_production_admit(uuid,uuid,text,bigint,jsonb)','EXECUTE');
 assert not has_table_privilege('authenticated','pitacco_private.food99_production_pilot','UPDATE');
 assert not has_table_privilege('service_role','pitacco_private.food99_production_admissions','INSERT');
 insert into auth.users(id,email) values(u,u::text||'@example.invalid');
 insert into public.stores(id,name) values(s,'Synthetic production fixture'),(other,'Synthetic other fixture');
 insert into public.store_members(store_id,user_id,role) values(s,u,'gestor');
 select revision into rev from public.pitacco_plan_catalog_signal where singleton;
 select x into terms from pitacco_private.plan_catalog_versions v0 cross join lateral jsonb_array_elements(v0.plans) x where v0.revision=rev and x->>'code'='free';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 values(s,rev,'free',(now() at time zone 'America/Sao_Paulo')::date-7,terms,u);
 begin
  perform pitacco_private.food99_production_admit(s,q,repeat('a',64),ts,r);
  raise exception 'TEST disabled bypass';
 exception when raise_exception then
  if sqlerrm<>'99FOOD_PRODUCTION_DISABLED' then raise;end if;
 end;
 insert into pitacco_private.food99_production_pilot(store_id,enabled,cutover_at) values(s,true,now()-interval '1 minute');
 begin
  perform pitacco_private.food99_production_admit(other,q,repeat('a',64),ts,r);
  raise exception 'TEST cross store bypass';
 exception when raise_exception then
  if sqlerrm<>'99FOOD_PRODUCTION_SCOPE' then raise;end if;
 end;
 begin
  perform pitacco_private.food99_production_admit(s,q,repeat('a',64),ts,r||'{"is_test":true}'::jsonb);
  raise exception 'TEST sandbox bypass';
 exception when raise_exception then
  if sqlerrm<>'99FOOD_PRODUCTION_RECEIPT' then raise;end if;
 end;
 begin
  perform pitacco_private.food99_production_admit(s,q,repeat('a',64),ts,r||'{"amount_to_collect":30}'::jsonb);
  raise exception 'TEST financial bypass';
 exception when raise_exception then
  if sqlerrm<>'99FOOD_PRODUCTION_PAYMENT' then raise;end if;
 end;
 assert pitacco_private.control_store_order_gate(s)->>'orders_blocked'='false';
 assert pitacco_private.control_store_order_gate(s)->>'plan_access'='ready';
 v:=pitacco_private.food99_production_admit(s,q,repeat('a',64),ts,r);
 assert v->>'status'='admitted';
 o:=(v->>'order_id')::uuid;
 assert pitacco_private.food99_production_admit(s,q,repeat('b',64),ts,r)->>'status'='duplicate';
 assert (select count(*)=1 from public.orders where store_id=s and receipt->>'external_order_id'='9000000000000000001');
 assert (select status='pending' and gross=34.5 from public.orders where id=o);
 assert not exists(select 1 from public.deliveries where order_id=o);
 assert not exists(select 1 from public.print_jobs where order_id=o);

 -- Paid own delivery with item and freight promotions; already accepted on 99Food.
 declare paid jsonb; recovered_order uuid; rq uuid:=gen_random_uuid();
 begin
  paid:=(r-'change_for')||jsonb_build_object('external_order_id','9000000000000000088','display_number','88','external_order_number','88',
   'provider_status',200,'discount',9,'delivery_fee_customer',0,'delivery_fee_discount',3,'total',22.5,
   'payment','ONLINE','payment_status','paid','payment_online',true,'payment_on_delivery',false,'collect_on_delivery',false,'amount_to_collect',0,
   'provider_pay_channel',260,'provider_paid_own_verified',true,'provider_original_payment_time',ts-10,'provider_recovery_observed_epoch',ts);
  v:=pitacco_private.food99_production_admit(s,rq,repeat('8',64),ts,paid);
  assert v->>'status'='admitted';
  recovered_order:=(v->>'order_id')::uuid;
  assert (select status='accepted' and preparation_status='preparing' and gross=22.5 and receipt->'provider_status'='200'::jsonb from public.orders where id=recovered_order);
  assert pitacco_private.commission_product_base_by_source('99food',paid)=2100;
  assert pitacco_private.food99_production_admit(s,rq,repeat('8',64),ts,paid)->>'status'='duplicate';
  assert not exists(select 1 from pitacco_private.food99_production_actions where order_id=recovered_order and action='confirm');
  assert not exists(select 1 from public.deliveries where order_id=recovered_order);
  begin
   perform pitacco_private.food99_production_admit(s,gen_random_uuid(),repeat('9',64),ts,paid||'{"external_order_id":"9000000000000000089","amount_to_collect":22.5}'::jsonb);
   raise exception 'TEST paid collection bypass';
  exception when raise_exception then
   if sqlerrm<>'99FOOD_PAID_OWN_REVIEW' then raise;end if;
  end;
 end;

 -- Accepted own offline with promotions: exact customer collection.
 declare offline jsonb; recovered_order uuid; rq uuid:=gen_random_uuid();
 begin
  offline:=r||jsonb_build_object('external_order_id','9000000000000000087','display_number','87','external_order_number','87',
   'provider_status',200,'discount',9,'delivery_fee_customer',0,'delivery_fee_discount',3,'total',22.5,
   'payment','CASH','payment_status','pending','payment_online',false,'payment_on_delivery',true,'collect_on_delivery',true,'amount_to_collect',22.5,
   'provider_pay_channel',153,'provider_verified_own',true,'provider_original_payment_time',0,'provider_recovery_observed_epoch',ts);
  v:=pitacco_private.food99_production_admit(s,rq,repeat('7',64),ts,offline);
  assert v->>'status'='admitted';
  recovered_order:=(v->>'order_id')::uuid;
  assert (select status='accepted' and preparation_status='preparing' and gross=22.5 and receipt->'amount_to_collect'='22.5'::jsonb from public.orders where id=recovered_order);
  assert not exists(select 1 from pitacco_private.food99_production_actions where order_id=recovered_order and action='confirm');
 end;

 -- A merchant requests an action; only the private worker reserves and commits.
 assert not has_function_privilege('anon','public.pitacco_99food_production_request(uuid,text,integer,text)','EXECUTE');
 assert not has_function_privilege('authenticated','pitacco_private.food99_production_reserve(uuid)','EXECUTE');
 assert not has_table_privilege('authenticated','pitacco_private.food99_production_actions','INSERT');
 perform set_config('request.jwt.claim.sub',u::text,true);
 assert public.pitacco_99food_production_capabilities(s,array[o])='[]'::jsonb;
 insert into public.print_sectors(store_id,sector,printer,width,copies,enabled,sources)
 values(s,'balcao','CI',80,1,true,array['99food']::text[]),(s,'ifood_only','CI',80,1,true,array['ifood']::text[]);
 update pitacco_private.food99_production_pilot set actions_enabled=true,print_enabled=true,delivery_enabled=true where store_id=s;
 assert public.pitacco_99food_production_capabilities(s,array[o])=jsonb_build_array(o);
 assert public.pitacco_99food_production_request(o,'confirm')->>'status'='queued';
 assert public.pitacco_99food_production_request(o,'confirm')->>'status'='queued';
 select id into action_id from pitacco_private.food99_production_actions where order_id=o and action='confirm';
 assert pitacco_private.food99_production_reserve(action_id);
 assert not pitacco_private.food99_production_reserve(action_id);
 assert not pitacco_private.food99_production_commit_preparation(action_id,200);
 assert pitacco_private.food99_production_record(action_id,'acknowledged',0);
 assert not exists(select 1 from public.print_jobs where order_id=o);
 assert not pitacco_private.food99_production_commit_preparation(action_id,400);
 assert pitacco_private.food99_production_commit_preparation(action_id,200);
 assert pitacco_private.food99_production_commit_preparation(action_id,200);
 assert (select status='accepted' and receipt->'provider_status'='200'::jsonb from public.orders where id=o);
 assert (select count(*)=1 from public.print_jobs where order_id=o and sector='balcao');
 assert not exists(select 1 from public.print_jobs where order_id=o and sector='ifood_only');
 assert not exists(select 1 from public.deliveries where order_id=o);
 assert public.pitacco_99food_production_request(o,'ready')->>'status'='queued';
 select id into action_id from pitacco_private.food99_production_actions where order_id=o and action='ready';
 assert pitacco_private.food99_production_reserve(action_id);
 assert pitacco_private.food99_production_record(action_id,'acknowledged',0);
 assert pitacco_private.food99_production_commit_preparation(action_id,200);
 assert (select preparation_status='ready' from public.orders where id=o);
 assert not exists(select 1 from public.deliveries where order_id=o and status in ('retirada','entregue'));
 assert (select count(*)=1 from public.deliveries where order_id=o and status='pendente' and courier_id is null and requires_delivery_code and latitude=-22.74 and longitude=-43.42);
 assert pitacco_private.food99_production_commit_preparation(action_id,200);
 assert (select count(*)=1 from public.deliveries where order_id=o);
 assert (select count(*)=1 from public.print_jobs where order_id=o);


 -- Synthetic journal tests, independent of courier movement and provider network.
 -- The real return workflow is installed later in the isolated test runner.
 declare
  driver uuid:=gen_random_uuid(); courier uuid:=gen_random_uuid(); delivery uuid; journal uuid;
 begin
  insert into auth.users(id,email) values(driver,driver::text||'@example.invalid');
  insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available)
  values(courier,driver,'Synthetic driver','propria',s,true,true);
  select id into delivery from public.deliveries where order_id=o;
  assert not has_table_privilege('authenticated','pitacco_private.food99_production_own_journal','INSERT');
  assert not has_function_privilege('service_role','pitacco_private.food99_prod_own_reserve(uuid,uuid,text,integer)','EXECUTE');
  assert pitacco_private.food99_prod_own_reserve(delivery,driver,'dispatch',200) is null;
  assert (select not own_logistics_enabled from pitacco_private.food99_production_pilot where store_id=s);
  insert into pitacco_private.food99_production_own_journal(store_id,order_id,delivery_id,courier_id,actor_id,action,expected_status)
  values(s,o,delivery,courier,driver,'dispatch',200) returning id into journal;
  assert not pitacco_private.food99_prod_own_can_send(journal,delivery,driver,'dispatch',200);
  assert not pitacco_private.food99_prod_own_commit_dispatch(journal,delivery,driver,400,ts);
  begin
   perform public.pitacco_99food_production_request(o,'cancel',1010);
   raise exception 'TEST competing merchant operation';
  exception when raise_exception then if sqlerrm<>'99FOOD_OWN_OPERATION_UNRESOLVED' then raise;end if;end;
  begin
   insert into pitacco_private.food99_production_own_journal(store_id,order_id,delivery_id,courier_id,actor_id,action,expected_status)
   values(s,o,delivery,courier,driver,'verify_code',400);
   raise exception 'TEST concurrent reservation';
  exception when unique_violation then null;end;
  assert pitacco_private.food99_prod_own_record(journal,'acknowledged',0);
  assert not pitacco_private.food99_prod_own_record(journal,'acknowledged',0);
  assert not pitacco_private.food99_prod_own_commit_dispatch(journal,delivery,driver,400,ts);
  assert not pitacco_private.food99_prod_own_reject_code(journal,400,12040);
  assert (select status='pendente' from public.deliveries where id=delivery);
  -- Test-only cleanup, no production journal deletion API.
  delete from pitacco_private.food99_production_own_journal where id=journal;
 end;

 -- Exercise the exact persisted setting consumed by the existing 99Food button.
 -- No real provider requests: all data and acknowledgements here are synthetic.
 insert into public.acceptance_settings(store_id,source,mode,enabled)
 values(s,'99food','manual',true)
 on conflict(store_id,source) do update set mode='manual',enabled=true;
 v:=pitacco_private.food99_production_admit(s,gen_random_uuid(),repeat('c',64),ts,
 r||'{"external_order_id":"9000000000000000004","display_number":"13","external_order_number":"13"}'::jsonb);
 assert v->>'status'='admitted';
 auto_order:=(v->>'order_id')::uuid;
 assert not pitacco_private.food99_production_auto_policy(s);
 assert pitacco_private.food99_production_enqueue_auto() is null;
 assert (select status='pending' from public.orders where id=auto_order);
 update public.acceptance_settings set mode='automatic',enabled=false where store_id=s and source='99food';
 assert not pitacco_private.food99_production_auto_policy(s);
 assert pitacco_private.food99_production_enqueue_auto() is null;
 update public.acceptance_settings set enabled=true where store_id=s and source='99food';
 assert pitacco_private.food99_production_auto_policy(s);
 assert pitacco_private.food99_production_enqueue_auto()->>'status'='queued';
 assert pitacco_private.food99_production_enqueue_auto() is null;
 select id into action_id from pitacco_private.food99_production_actions where order_id=auto_order and action='confirm';
 assert (select actor_id is null and state='queued' from pitacco_private.food99_production_actions where id=action_id);
 assert pitacco_private.food99_production_can_send(action_id,false);
 update public.acceptance_settings set mode='manual' where store_id=s and source='99food';
 assert not pitacco_private.food99_production_can_send(action_id,false);
 assert not pitacco_private.food99_production_reserve(action_id);
 update public.acceptance_settings set mode='automatic' where store_id=s and source='99food';
 assert pitacco_private.food99_production_reserve(action_id);
 assert pitacco_private.food99_production_can_send(action_id,true);
 update public.acceptance_settings set mode='manual' where store_id=s and source='99food';
 assert not pitacco_private.food99_production_can_send(action_id,true);
 update public.acceptance_settings set mode='automatic' where store_id=s and source='99food';
 assert pitacco_private.food99_production_can_send(action_id,true);
 assert pitacco_private.food99_production_record(action_id,'acknowledged',0);
 -- After the remote acknowledgement, switching off must NOT lose the confirmed action.
 update public.acceptance_settings set mode='manual' where store_id=s and source='99food';
 assert pitacco_private.food99_production_commit_preparation(action_id,200);
 assert (select status='accepted' and preparation_status='preparing' from public.orders where id=auto_order);
 assert (select count(*)=1 from public.print_jobs where order_id=auto_order);
 assert (select count(*)=1 from pitacco_private.food99_production_actions where order_id=auto_order and action='confirm');


 -- Cancellation is confirmed by fresh scoped detail, never a callback alone.
 assert not has_function_privilege('authenticated','pitacco_private.food99_production_reconcile_cancel(text,uuid,integer,bigint)','EXECUTE');
 assert pitacco_private.food99_production_reconcile_cancel('9000000000000000001',q,921,ts-100)->>'status'='review';
 assert pitacco_private.food99_production_reconcile_cancel('9000000000000000001',gen_random_uuid(),921,ts)->>'status'='not_admitted';
 assert public.pitacco_99food_production_request(o,'cancel',1010)->>'status'='queued';
 select id into action_id from pitacco_private.food99_production_actions where order_id=o and action='cancel';
 assert pitacco_private.food99_production_can_send(action_id,false);
 assert pitacco_private.food99_production_reserve(action_id);
 assert pitacco_private.food99_production_can_send(action_id,true);
 assert pitacco_private.food99_production_record(action_id,'acknowledged',0);
 assert pitacco_private.food99_production_reconcile_cancel('9000000000000000001',q,921,floor(extract(epoch from clock_timestamp()))::bigint)->>'status'='cancelled';
 assert (select status='cancelled' and receipt->'provider_status'='921'::jsonb and receipt->'provider_refund_review_required'='true'::jsonb from public.orders where id=o);
 assert (select status='cancelada' from public.deliveries where order_id=o);
 assert (select state='committed' from pitacco_private.food99_production_actions where id=action_id);
 assert pitacco_private.food99_production_reconcile_cancel('9000000000000000001',q,921,floor(extract(epoch from clock_timestamp()))::bigint)->>'status'='duplicate';

 -- Exercise the new real-shape native admission, with unknown customer total.
 declare nr jsonb; native_id uuid; nq uuid:=gen_random_uuid(); nt bigint;
 begin
  nt:=floor(extract(epoch from clock_timestamp()))::bigint;
  nr:=(r-'provider_dispatch'-'change_for')||'{"logistics":"marketplace","external_order_id":"9000000000000000022","display_number":"22","external_order_number":"22","address":"","items":[{"name":"Produto","quantity":1,"unit_price":39.90,"total":39.90,"modifiers":[]}],"subtotal":39.90,"discount":19.95,"delivery_fee_discount":4.99,"provider_store_charged_delivery":4.99,"provider_merchant_rule_basis":9.97,"provider_merchant_rule_basis_kind":"products_minus_item_and_delivery_discounts_minus_store_freight","provider_customer_total_unknown":true,"provider_customer_total":null,"total":null,"payment":"PIX","payment_status":"paid","payment_online":true,"amount_to_collect":0,"collect_on_delivery":false,"payment_on_delivery":false}'::jsonb;
  assert pitacco_private.food99_native_financial_basis(nr)=997;
  assert pitacco_private.commission_product_base_by_source('99food',nr)=997;
  assert pitacco_private.commission_product_base_by_source('proprio',nr)=1995;
  assert pitacco_private.food99_native_financial_basis(nr||'{"provider_merchant_rule_basis":99}'::jsonb) is null;
  begin
   perform pitacco_private.food99_production_admit(s,nq,repeat('e',64),nt,nr);
   raise exception 'TEST native disabled bypass';
  exception when raise_exception then if sqlerrm<>'99FOOD_NATIVE_ADMISSION_DISABLED' then raise;end if;end;
  update pitacco_private.food99_production_pilot set partner_status_enabled=true where store_id=s;
  begin
   perform pitacco_private.food99_production_admit(s,nq,repeat('e',64),nt,nr||'{"provider_merchant_rule_basis":0}'::jsonb);
   raise exception 'TEST native financial bypass';
  exception when raise_exception then if sqlerrm<>'99FOOD_PRODUCTION_FINANCIAL' then raise;end if;end;
  begin
   perform pitacco_private.food99_production_admit(s,nq,repeat('e',64),nt,nr||'{"amount_to_collect":9.97}'::jsonb);
   raise exception 'TEST native collection bypass';
  exception when raise_exception then if sqlerrm<>'99FOOD_PRODUCTION_PAYMENT' then raise;end if;end;
  v:=pitacco_private.food99_production_admit(s,nq,repeat('e',64),nt,nr);
  assert v->>'status'='admitted';
  native_id:=(v->>'order_id')::uuid;
  assert pitacco_private.food99_production_admit(s,nq,repeat('f',64),nt,nr)->>'status'='duplicate';
  assert (select gross=9.97 and receipt->'total'='null'::jsonb and status='pending' from public.orders where id=native_id);
  assert public.pitacco_99food_production_request(native_id,'confirm')->>'status'='queued';
  select id into action_id from pitacco_private.food99_production_actions where order_id=native_id and action='confirm';
  assert pitacco_private.food99_production_reserve(action_id);
  assert pitacco_private.food99_production_record(action_id,'acknowledged',0);
  assert pitacco_private.food99_production_commit_preparation(action_id,200);
  assert public.pitacco_99food_production_request(native_id,'ready')->>'status'='queued';
  select id into action_id from pitacco_private.food99_production_actions where order_id=native_id and action='ready';
  assert pitacco_private.food99_production_reserve(action_id);
  assert pitacco_private.food99_production_record(action_id,'acknowledged',0);
  assert pitacco_private.food99_production_commit_preparation(action_id,400);
  assert (select status='accepted' and preparation_status='ready' from public.orders where id=native_id);
  assert not exists(select 1 from public.deliveries where order_id=native_id);
  assert (select count(*)=1 from public.print_jobs where order_id=native_id);
  assert pitacco_private.food99_production_complete_native('9000000000000000022',nq,nt,nt)='advance';
  assert (select status='accepted' and preparation_status='completed' and receipt->'provider_status'='600'::jsonb and gross=9.97 from public.orders where id=native_id);
  assert pitacco_private.food99_production_complete_native('9000000000000000022',nq,nt,nt)='duplicate';
  assert not exists(select 1 from public.deliveries where order_id=native_id);
  declare offline_id uuid; offline_request uuid:=gen_random_uuid(); offline_receipt jsonb;
  begin
   offline_receipt:=nr||jsonb_build_object('external_order_id','9000000000000000086','display_number','86','external_order_number','86',
    'provider_status',200,'payment','CASH','payment_status','pending','payment_online',false,'provider_pay_channel',153,
    'provider_verified_platform',true,'provider_platform_payment_on_delivery',true,'provider_platform_store_collection',20,
    'provider_recovery_observed_epoch',floor(extract(epoch from clock_timestamp()))::bigint);
   v:=pitacco_private.food99_production_admit(s,offline_request,repeat('6',64),nt,offline_receipt);
   assert v->>'status'='admitted';
   offline_id:=(v->>'order_id')::uuid;
   assert (select status='accepted' and receipt->'amount_to_collect'='0'::jsonb and receipt->'provider_platform_store_collection'='20'::jsonb from public.orders where id=offline_id);
   assert not exists(select 1 from public.deliveries where order_id=offline_id);
  end;
  update pitacco_private.food99_production_pilot set partner_status_enabled=false where store_id=s;
 end;

 -- Synthetic rows test only the logistics guard, not production admission.
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',34.5,gen_random_uuid(),r||'{"logistics":"marketplace","external_order_id":"9000000000000000002"}'::jsonb) returning id into partner;
 begin
  insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status)
  values(s,partner,'Fixture','Fixture','99food','loja','pendente');
  raise exception 'TEST partner assigned to own fleet';
 exception when check_violation then if sqlerrm<>'99FOOD_NATIVE_PARTNER_NO_OWN_DISPATCH' then raise;end if;end;
 insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status)
 values(s,partner,'Fixture','Fixture','99food','marketplace','pendente');
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',34.5,gen_random_uuid(),r||'{"logistics":"retirada","external_order_id":"9000000000000000003"}'::jsonb) returning id into pickup;
 begin
  insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,status)
  values(s,pickup,'Fixture','Fixture','99food','loja','pendente');
  raise exception 'TEST pickup incorrectly dispatched';
 exception when check_violation then if sqlerrm<>'99FOOD_NO_DELIVERY_FOR_PICKUP_OR_UNKNOWN' then raise;end if;end;
 -- Synthetic admission exclusively tests partner snapshot persistence,
 -- not permission to admit marketplace orders in production.
 assert not has_table_privilege('authenticated','pitacco_private.food99_production_partner_status','SELECT');
 assert not has_function_privilege('service_role','pitacco_private.food99_production_record_partner(text,uuid,bigint,integer,integer,bigint)','EXECUTE');
 assert pitacco_private.food99_production_record_partner('9000000000000000002',(select request_id from public.orders where id=partner),ts,140,200,ts)='disabled';
 insert into pitacco_private.food99_production_admissions(store_id,provider_order_id,request_id,order_id,event_digest)
 select s,'9000000000000000002',request_id,id,repeat('d',64) from public.orders where id=partner;
 update pitacco_private.food99_production_pilot set partner_status_enabled=true where store_id=s;
 ts:=floor(extract(epoch from clock_timestamp()))::bigint;
 assert pitacco_private.food99_production_record_partner('9000000000000000002',q,ts,140,200,ts)='not_admitted';
 assert pitacco_private.food99_production_record_partner('9000000000000000001',q,ts,140,200,ts)='not_admitted';
 assert pitacco_private.food99_production_record_partner('9000000000000000002',(select request_id from public.orders where id=partner),ts,140,200,ts)='advance';
 assert pitacco_private.food99_production_record_partner('9000000000000000002',(select request_id from public.orders where id=partner),ts-1,130,200,ts)='stale';
 assert pitacco_private.food99_production_record_partner('9000000000000000002',(select request_id from public.orders where id=partner),ts,140,200,ts)='duplicate';
 assert pitacco_private.food99_production_record_partner('9000000000000000002',(select request_id from public.orders where id=partner),ts,150,200,ts)='review';
 assert pitacco_private.food99_production_record_partner('9000000000000000002',(select request_id from public.orders where id=partner),ts+1,160,200,ts)='advance';
 assert (select state='checking' from pitacco_private.food99_production_partner_status where order_id=partner);
 assert not has_table_privilege('authenticated','pitacco_private.food99_production_rider','SELECT');
 assert not has_function_privilege('authenticated','pitacco_private.food99_production_record_rider(text,uuid,bigint,integer,integer,bigint,text,text)','EXECUTE');
 assert not has_function_privilege('service_role','pitacco_private.food99_production_record_rider(text,uuid,bigint,integer,integer,bigint,text,text)','EXECUTE');
 assert pitacco_private.food99_production_record_rider('9000000000000000002',q,ts+1,160,200,ts,'Fixture','11999999999')='not_admitted';
 assert pitacco_private.food99_production_record_rider('9000000000000000002',(select request_id from public.orders where id=partner),ts+1,160,200,ts,'Fixture','11999999999')='advance';
 assert public.pitacco_99food_partner_statuses(s,array[partner])->0->>'rider_name'='Fixture';
 assert public.pitacco_99food_partner_statuses(s,array[partner])->0->>'rider_phone'='11999999999';
 assert pitacco_private.food99_production_record_rider('9000000000000000002',(select request_id from public.orders where id=partner),ts,140,200,ts,'Old','11888888888')='stale';
 assert public.pitacco_99food_partner_statuses(s,array[partner])->0->>'rider_name'='Fixture';
 assert pitacco_private.food99_production_record_rider('9000000000000000002',(select request_id from public.orders where id=partner),ts+1,180,200,ts,'Old','11888888888')='advance';
 assert public.pitacco_99food_partner_statuses(s,array[partner])->0->>'rider_name' is null;
 assert public.pitacco_99food_partner_statuses(s,array[partner])->0->>'rider_phone' is null;

 assert pitacco_private.food99_production_record_partner('9000000000000000002',(select request_id from public.orders where id=partner),ts,120,600,ts)='advance';
 assert (select state='delivered' and provider_timestamp=ts+1 from pitacco_private.food99_production_partner_status where order_id=partner);
 assert pitacco_private.food99_production_record_partner('9000000000000000002',(select request_id from public.orders where id=partner),ts+2,140,200,ts)='review';
 assert pitacco_private.food99_production_record_partner('9000000000000000002',(select request_id from public.orders where id=partner),ts+2,160,600,ts)='duplicate';
 assert (select status='pending' and gross=34.5 from public.orders where id=partner);
 assert (select status='pendente' and courier_id is null from public.deliveries where order_id=partner);
 -- Read-only manager access: only this tenant and explicitly requested orders.
 assert not has_function_privilege('anon','public.pitacco_99food_partner_statuses(uuid,uuid[])','EXECUTE');
 assert has_function_privilege('authenticated','public.pitacco_99food_partner_statuses(uuid,uuid[])','EXECUTE');
 assert public.pitacco_99food_partner_statuses(s,array[o])='[]'::jsonb;
 assert jsonb_array_length(public.pitacco_99food_partner_statuses(s,array[partner]))=1;
 assert public.pitacco_99food_partner_statuses(s,array[partner])->0->>'state'='delivered';
 begin
  perform public.pitacco_99food_partner_statuses(other,array[partner]);
  raise exception 'TEST cross tenant partner snapshot';
 exception when insufficient_privilege then null;end;
 update pitacco_private.food99_production_pilot set partner_status_enabled=false where store_id=s;
 assert public.pitacco_99food_partner_statuses(s,array[partner])='[]'::jsonb;
end $test$;
rollback;
