begin;
-- Synthetic orders only; grants below exist solely in this rollback rehearsal.
insert into auth.users(id,email,email_confirmed_at) values ('ab100000-0000-0000-0000-000000000001','hub-manager@example.invalid',now());
insert into public.stores(id,name) values ('ab200000-0000-0000-0000-000000000001','Hub A'),('ab200000-0000-0000-0000-000000000002','Hub B');
insert into public.store_members(store_id,user_id,role) values ('ab200000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000001','gestor');
-- Use the real commercial plan flow for both synthetic stores. Do not disable
-- the mandatory plan gate or modify the production billing rules.
insert into public.store_members(store_id,user_id,role) values ('ab200000-0000-0000-0000-000000000002','ab100000-0000-0000-0000-000000000001','gestor');
select set_config('request.jwt.claim.sub','ab100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"sub":"ab100000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select public.pitacco_merchant_confirm_plan_change('ab200000-0000-0000-0000-000000000001','free','2026-11-24-v4');
select public.pitacco_merchant_confirm_plan_change('ab200000-0000-0000-0000-000000000002','free','2026-11-24-v4');
delete from public.store_members where store_id='ab200000-0000-0000-0000-000000000002' and user_id='ab100000-0000-0000-0000-000000000001';
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values
 ('ab300000-0000-0000-0000-000000000001','ab200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','ready','{}'),
 ('ab300000-0000-0000-0000-000000000002','ab200000-0000-0000-0000-000000000002','Delivery próprio',20,'proprio','accepted','ready','{}'),
 ('ab300000-0000-0000-0000-000000000003','ab200000-0000-0000-0000-000000000001','iFood',20,'ifood','accepted','ready','{}');
update pitacco_private.integration_provider_release set connector_ready=true,production_approved=true,platform_enabled=true where provider in ('lalamove','uber-direct','ifood-shipping');
insert into pitacco_private.integration_store_connection(store_id,provider,store_eligible,connected,credentials_verified,store_enabled,capabilities)
 select 'ab200000-0000-0000-0000-000000000001',p,true,true,true,true,array['delivery.quote','delivery.dispatch'] from unnest(array['lalamove','uber-direct','ifood-shipping']) p;
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext)
 select p,'production','ab200000-0000-0000-0000-000000000001',1,'fixture','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA' from unnest(array['lalamove','uber-direct']) p;
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('ifood-shipping','sandbox','ab200000-0000-0000-0000-000000000001',1,'fixture','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
do $test$ begin
 assert not has_function_privilege('authenticated','public.pitacco_delivery_hub_reserve(uuid,uuid,uuid,bigint)','execute');
 assert not has_function_privilege('authenticated','public.pitacco_delivery_hub_quote_record(uuid,uuid,text,text,bigint,integer,jsonb)','execute');
 assert not has_table_privilege('authenticated','pitacco_private.integration_hub_quote','select');
end $test$;
set local role service_role;
do $test$ declare
 s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';f text;
 q jsonb;j jsonb;t bigint:=floor(extract(epoch from clock_timestamp())*1000)::bigint;
begin
 f:=public.pitacco_delivery_hub_snapshot(s,o);
 q:=jsonb_build_object('storeId',s,'orderId',o,'provider','lalamove','environment','production','accountReference','fixture-lala','credentialRevision',1,'connectionRevision',1,'releaseRevision',1,'routeRevision',1,'estimateId','bike_fixture','externalOrderId','fixture','vehicle','bike','vehicleVerified',true,'currency','BRL','feeCents',700,'durationMinutes',null,'distanceMeters',2500,'createdAt',t,'expiresAt',t+300000,'serviceType','BIKE_FIXTURE','stopIds',jsonb_build_array('stop1','stop2'));
 begin perform public.pitacco_delivery_hub_snapshot(s,'ab300000-0000-0000-0000-000000000002');raise exception 'cross store read';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_delivery_hub_snapshot(s,'ab300000-0000-0000-0000-000000000003');raise exception 'marketplace accepted';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_delivery_hub_quote_record(s,o,'sandbox',f,1,2500,jsonb_build_array(q));raise exception 'mixed environment';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_delivery_hub_quote_record(s,o,'production',f,1,3001,jsonb_build_array(q));raise exception 'bike beyond range';exception when check_violation then null;end;
 begin perform public.pitacco_delivery_hub_quote_record(s,o,'production',f,1,2500,jsonb_build_array(q||'{"releaseRevision":999}'::jsonb));raise exception 'stale release';exception when insufficient_privilege then null;end;
 j:=public.pitacco_delivery_hub_quote_record(s,o,'production',f,1,2500,jsonb_build_array(q,q||'{"provider":"uber-direct","accountReference":"fixture-uber","estimateId":"moto_fixture","vehicle":"moto","feeCents":900}'::jsonb));
 assert jsonb_array_length(j)=2;
 perform set_config('pitacco.hub_test_q1',j->0->>'quoteId',true);
 perform set_config('pitacco.hub_test_q2',j->1->>'quoteId',true);
 q:=(q-'serviceType'-'stopIds')||'{"provider":"ifood-shipping","environment":"sandbox","accountReference":"fixture-ifood","estimateId":"ifood_fixture","vehicle":"provider_assigned","vehicleVerified":false,"serviceVerified":true,"distanceMeters":7000,"durationMinutes":30}'::jsonb;
 begin perform public.pitacco_delivery_hub_quote_record(s,o,'sandbox',f,1,null,jsonb_build_array(q||'{"serviceVerified":false}'::jsonb));raise exception 'unverified service accepted';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_delivery_hub_quote_record(s,o,'production',f,1,null,jsonb_build_array(q||'{"environment":"production"}'::jsonb));raise exception 'live assigned vehicle accepted';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_delivery_hub_quote_record(s,o,'sandbox',f,1,null,jsonb_build_array(q||'{"distanceMeters":7001}'::jsonb));raise exception 'distance over limit';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_delivery_hub_quote_record(s,o,'sandbox',f,1,null,jsonb_build_array(q));
 assert jsonb_array_length(j)=1;
 perform set_config('pitacco.hub_test_ifood',j->0->>'quoteId',true);
end $test$;
reset role;
grant execute on function public.pitacco_delivery_hub_reserve(uuid,uuid,uuid,bigint),public.pitacco_delivery_hub_release_unsent(uuid,uuid,uuid) to authenticated;
set local role authenticated;
select set_config('request.jwt.claim.sub','ab100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';q1 uuid:=current_setting('pitacco.hub_test_q1')::uuid;q2 uuid:=current_setting('pitacco.hub_test_q2')::uuid;j jsonb;
begin
 begin perform public.pitacco_delivery_hub_reserve(s,o,current_setting('pitacco.hub_test_ifood')::uuid,700);raise exception 'informational estimate reserved';exception when object_not_in_prerequisite_state then null;end;
 begin perform public.pitacco_delivery_hub_reserve(s,o,q1,1);raise exception 'wrong fee';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_delivery_hub_reserve(s,o,q1,700);
 assert j->>'operational'='false' and j->>'state'='reserved';
 begin perform public.pitacco_delivery_hub_reserve(s,o,q2,900);raise exception 'double provider reservation';exception when unique_violation then null;end;
 perform public.pitacco_delivery_hub_release_unsent(s,o,(j->>'reservationId')::uuid);
 j:=public.pitacco_delivery_hub_reserve(s,o,q2,900);
 perform set_config('pitacco.hub_test_reservation',j->>'reservationId',true);
end $test$;
reset role;
update pitacco_private.integration_hub_dispatch set state='uncertain' where id=current_setting('pitacco.hub_test_reservation')::uuid;
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_delivery_hub_release_unsent('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001',current_setting('pitacco.hub_test_reservation')::uuid);raise exception 'uncertain reservation released';exception when object_not_in_prerequisite_state then null;end;
end $test$;
reset role;
-- A production-shaped synthetic uncertain reservation excludes legacy delivery
-- creation, without releasing it or touching the sale.
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';d uuid:=current_setting('pitacco.hub_test_reservation')::uuid;
begin
 assert not has_function_privilege('authenticated','pitacco_private.integration_hub_request_cancel(uuid,uuid,uuid)','execute');
 assert not has_table_privilege('authenticated','pitacco_private.integration_hub_cancel_intent','select');
 begin
  insert into public.deliveries(store_id,order_id,customer_name,address,source,logistics_provider,deliver_by) values(s,o,'Fixture','Test','proprio','loja',now()+interval '1 hour');
  raise exception 'TEST FAILURE legacy dispatch allowed';
 exception when object_not_in_prerequisite_state then null;end;
 begin perform pitacco_private.integration_hub_request_cancel(s,o,d);raise exception 'TEST FAILURE uncertain cancellation allowed';exception when object_not_in_prerequisite_state then null;end;
end $test$;
update pitacco_private.integration_hub_dispatch set state='submitted',provider_reference='synthetic_fixture' where id=current_setting('pitacco.hub_test_reservation')::uuid;
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';d uuid:=current_setting('pitacco.hub_test_reservation')::uuid;j jsonb;k jsonb;
begin
 j:=pitacco_private.integration_hub_request_cancel(s,o,d);
 k:=pitacco_private.integration_hub_request_cancel(s,o,d);
 assert j=k and j->>'state'='awaiting_review' and j->>'operational'='false' and j->>'allowNewDispatch'='false';
 assert (select count(*)=1 from pitacco_private.integration_hub_cancel_intent where dispatch_id=d);
 assert (select state='submitted' from pitacco_private.integration_hub_dispatch where id=d);
 begin perform pitacco_private.integration_hub_request_cancel('ab200000-0000-0000-0000-000000000002',o,d);raise exception 'TEST FAILURE cross-store cancel';exception when insufficient_privilege then null;end;
end $test$;
update public.orders set receipt='{"address":"changed fixture"}' where id='ab300000-0000-0000-0000-000000000001';
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_delivery_hub_reserve('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001',current_setting('pitacco.hub_test_q1')::uuid,700);raise exception 'stale order';exception when serialization_failure then null;end;
end $test$;
reset role;
rollback;
