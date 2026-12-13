-- Rollback-only integration against the existing staged SQL contracts.
begin;
do $test$
declare s uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); c uuid; o uuid; d uuid; q uuid:=gen_random_uuid(); j uuid; k uuid; ready_j uuid; req uuid; route uuid; intent uuid; dispatch_journal uuid; rejected boolean:=false;
 r jsonb:='{"source":"99food","is_test":true,"test":true,"environment":"sandbox","provider_sandbox":true,"provider_status":100,"external_order_id":"9000000000000000001","display_number":"5","logistics":"loja","customer":"CI","address":"Rua Exemplo, 97, Bairro, Nova Iguaçu, RJ","payment":"CASH","payment_status":"pending","collect_on_delivery":true,"amount_to_collect":192.99,"subtotal":185,"discount":0,"delivery_fee_customer":1,"provider_service_fee":6.99,"total":192.99,"items":[{"name":"Item A","quantity":1,"unit_price":185,"modifiers":[]}]}'::jsonb;
begin
 insert into auth.users(id,email) values(a,'99food-dispatch-journal-ci@example.invalid');
 insert into public.profiles(id,email,role) values(a,'99food-local-ready-ci@example.invalid','gestor') on conflict(id) do update set role='gestor';
 insert into public.stores(id,name,delivery_mode,dispatch_mode,max_orders_per_trip,latitude,longitude)
 values(s,'99Food local ready CI','propria','automatico',3,-22.7,-43.45);
 insert into public.store_members(store_id,user_id,role) values(s,a,'gestor');
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select s,v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,a from pitacco_private.plan_catalog_versions v
 cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into public.couriers(user_id,name,fleet_type,store_id,active,available)
 values(a,'Courier CI','propria',s,true,true) returning id into c;
 insert into pitacco_private.food99_dispatch_pilots(store_id,enabled,cutover_at) values(s,true,now()-interval '1 minute');
 insert into pitacco_private.food99_preparation_pilots(store_id,enabled) values(s,true);
 insert into pitacco_private.food99_departure_pilots(store_id,enabled,cutover_at) values(s,true,now()-interval '1 minute');
 insert into public.orders(store_id,channel,source,status,preparation_status,gross,request_id,receipt)
 values(s,'99Food','99food','pending','preparing',192.99,q,r) returning id into o;
 j:=pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',a,'confirm',100);
 assert pitacco_private.food99_record_action(j,'api_acknowledged',0);
 assert pitacco_private.food99_commit_preparation(j,200);
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);
 assert public.pitacco_99food_request_preparation(o,'ready')->>'status'='queued';
 select id into strict req from pitacco_private.food99_preparation_requests where order_id=o and action='ready';
 assert pitacco_private.food99_claim_preparation(s)->>'id'=req::text;
 assert not pitacco_private.food99_commit_local_ready(req,r->>'external_order_id',200,clock_timestamp());
 ready_j:=pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',a,'ready',200);
 assert ready_j is not null;
 assert pitacco_private.food99_record_action(ready_j,'api_acknowledged',0);
 assert pitacco_private.food99_commit_local_ready(req,r->>'external_order_id',200,clock_timestamp());
 assert pitacco_private.food99_has_local_ready(s,o);
 select id into strict d from public.deliveries where order_id=o;
 assert (select receipt->'provider_status'='200'::jsonb from public.orders where id=o);
 assert public.auto_assign_delivery(s) is null,'automatic allocation still needs real facts';
 -- A receipt flag is insufficient, even with real coordinates.
 delete from pitacco_private.food99_local_ready_proofs where order_id=o;
 begin
  perform public.assign_order_courier(d,c,false);
 exception when check_violation then rejected:=true;end;
 assert rejected,'assignment must fail without proof';
 insert into pitacco_private.food99_local_ready_proofs(order_id,store_id,request_id,actor_id,provider_order_id,observed_at,journal_id)
 values(o,s,req,a,r->>'external_order_id',clock_timestamp(),ready_j);
 route:=public.assign_order_courier(d,c,false);
 assert route is not null,'manual allocation before external dispatch';
 assert (select status='atribuida' and courier_id=c and collected_at is null from public.deliveries where id=d);
 assert not exists(select 1 from pitacco_private.food99_departure_intents where order_id=o),'allocation is not departure';
 assert (select receipt->'provider_status'='200'::jsonb from public.orders where id=o);
 -- Enrollment is explicit, time bounded and no GPS required for info.
 assert pitacco_private.food99_arrival_probe_candidate(s,'info') is null,'not enrolled';
 update public.couriers set name='Teste Entregador',phone='21900000000' where id=c;
 update public.deliveries set deliver_by=clock_timestamp()+interval '15 minutes' where id=d;
 insert into pitacco_private.food99_arrival_probe_enrollment(order_id,store_id,pickup_eta,expires_at) values(o,s,clock_timestamp()+interval '2 minutes',clock_timestamp()+interval '1 hour');
 assert pitacco_private.food99_arrival_probe_candidate(s,'info') is null,'disabled enrollment';
 update pitacco_private.food99_arrival_probe_enrollment set enabled=true where order_id=o;
 assert pitacco_private.food99_arrival_probe_candidate(s,'info')->>'probePhase'='allocation';
 assert pitacco_private.food99_arrival_probe_candidate(s,'pretrack') is null,'no GPS on allocation';
 insert into pitacco_private.food99_arrival_probe_attempts(order_id,delivery_id,courier_id,phase,method,before_status,after_status,provider_errno,state)
 values(o,d,c,'allocation','info',200,200,0,'observed');
 assert pitacco_private.food99_arrival_probe_candidate(s,'info') is null,'no duplicate allocation';
 update public.deliveries set status='aceita',collected_at=clock_timestamp() where id=d;
 assert pitacco_private.food99_arrival_probe_candidate(s,'info')->>'probePhase'='store_arrival';
 assert pitacco_private.food99_arrival_probe_candidate(s,'pretrack') is null,'GPS opt-in separate';
 -- Synthetic intent only: departure capture has a separate dedicated test.
 update public.delivery_batches set departed_at=clock_timestamp() where id=route;
 update public.deliveries set status='retirada',collected_at=clock_timestamp() where id=d;
 insert into pitacco_private.food99_departure_intents(store_id,order_id,delivery_id,courier_id,actor_id,request_id,external_order_id)
 values(s,o,d,c,a,q,r->>'external_order_id') returning id into intent;
 assert pitacco_private.food99_claim_departure(s)->>'id'=intent::text;
 assert pitacco_private.food99_claim_departure(s) is null,'no duplicate claim';
 assert pitacco_private.food99_retry_unsent_departure(intent),'unsent claim may retry';
 assert pitacco_private.food99_claim_departure(s)->>'id'=intent::text;
 update public.couriers set name='Teste Entregador',phone='21900000000' where id=c;
 update public.deliveries set deliver_by=clock_timestamp()+interval '15 minutes' where id=d;
 assert pitacco_private.food99_load_departure(intent,s,d,a,r->>'external_order_id')->>'departureAuthorized'='true';
 assert pitacco_private.food99_load_departure(intent,s,d,gen_random_uuid(),r->>'external_order_id') is null;
 assert pitacco_private.food99_reserve_departure(intent,d,gen_random_uuid(),r->>'external_order_id',200) is null,'wrong actor';
 assert pitacco_private.food99_reserve_departure(intent,d,a,'9000000000000000002',200) is null,'wrong provider order';
 assert pitacco_private.food99_reserve_departure(intent,d,a,r->>'external_order_id',400) is null,'already dispatched';
 dispatch_journal:=pitacco_private.food99_reserve_departure(intent,d,a,r->>'external_order_id',200);
 assert dispatch_journal is not null,'shared reservation';
 assert not pitacco_private.food99_retry_unsent_departure(intent),'journal prevents retry';
 assert pitacco_private.food99_reserve_departure(intent,d,a,r->>'external_order_id',200) is null,'no duplicate reservation';
 assert pitacco_private.food99_reserve_action(s,o,q,r->>'external_order_id',a,'cancel',200) is null,'shared journal blocks concurrent cancellation';
 assert not pitacco_private.food99_commit_departure(dispatch_journal,d,400),'ack required';
 assert pitacco_private.food99_record_action(dispatch_journal,'api_acknowledged',0);
 assert not pitacco_private.food99_commit_departure(dispatch_journal,d,200),'fresh official 400 or 500 required';
 assert not pitacco_private.food99_commit_departure(dispatch_journal,d,600),'cannot complete';
 assert pitacco_private.food99_commit_departure(dispatch_journal,d,400);
 assert not pitacco_private.food99_commit_departure(dispatch_journal,d,400),'no duplicate commit';
 assert (select state='confirmed' from pitacco_private.food99_departure_intents where id=intent);
 assert (select state='committed' and provider_status=400 from pitacco_private.food99_action_journal where id=dispatch_journal);
 assert (select status='accepted' and preparation_status='ready' and receipt->'provider_status'='400'::jsonb from public.orders where id=o);
 assert (select status='retirada' and arrived_at is null and delivery_code_verified_at is null from public.deliveries where id=d),'dispatch never synthesizes arrival or completion';

 assert pitacco_private.food99_tracking_candidate(s) is null,'no GPS sample';
 insert into public.courier_positions(courier_id,latitude,longitude,accuracy_m,observed_at) values(c,-22.7,-43.45,10,clock_timestamp()-interval '70 seconds')
 on conflict(courier_id) do update set observed_at=excluded.observed_at;
 assert pitacco_private.food99_tracking_candidate(s) is null,'stale GPS excluded';
 update public.courier_positions set observed_at=clock_timestamp() where courier_id=c;
 assert pitacco_private.food99_tracking_candidate(s)->>'gpsCourierId'=c::text;
 assert pitacco_private.food99_claim_tracking_sample(s,d,(pitacco_private.food99_tracking_candidate(s)->'coordinate'->>'timestamp')::bigint);
 assert pitacco_private.food99_tracking_candidate(s) is null,'no repeat sample';
 update pitacco_private.food99_tracking_cursor set attempted_at=clock_timestamp()-interval '20 seconds',observed_epoch=observed_epoch-10 where delivery_id=d;
 assert pitacco_private.food99_tracking_candidate(s) is not null,'new sample after interval';
 update public.deliveries set arrived_at=clock_timestamp() where id=d;
 assert pitacco_private.food99_arrival_probe_candidate(s,'info')->>'probePhase'='customer_arrival';
 assert pitacco_private.food99_tracking_candidate(s) is null,'no-GPS arrival probe precedes tracking';
 insert into pitacco_private.food99_arrival_probe_attempts(order_id,delivery_id,courier_id,phase,method,before_status,after_status,provider_errno,state)
 values(o,d,c,'customer_arrival','info',400,400,0,'observed');
 assert pitacco_private.food99_arrival_probe_candidate(s,'info') is null,'one attempt per phase';
 assert pitacco_private.food99_tracking_candidate(s) is not null,'tracking resumes after observation';
 assert (select receipt->'provider_status'='400'::jsonb from public.orders where id=o),'probe never changes order status';
 assert not has_table_privilege('authenticated','pitacco_private.food99_arrival_probe_enrollment','INSERT');
 assert not has_function_privilege('authenticated','pitacco_private.food99_claim_arrival_probe(uuid,uuid,uuid,text,text,integer,text,bigint,bigint)','EXECUTE');
 update pitacco_private.food99_departure_pilots set enabled=false where store_id=s;
 assert pitacco_private.food99_tracking_candidate(s) is null,'disabled pilot stops GPS';
 assert not has_function_privilege('authenticated','pitacco_private.food99_claim_tracking_sample(uuid,uuid,bigint)','EXECUTE');
 assert not has_function_privilege('authenticated','pitacco_private.food99_reserve_departure(uuid,uuid,uuid,text,integer)','EXECUTE');
 assert not has_function_privilege('service_role','pitacco_private.food99_commit_departure(uuid,uuid,integer)','EXECUTE');
end $test$;
rollback;
