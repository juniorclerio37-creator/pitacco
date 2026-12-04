-- Run after integration-hub-ifood-external-pre-pickup.sql in disposable DB.
begin;
insert into auth.users(id,email) values('10000000-0000-0000-0000-000000000391','return-manager@example.invalid');
insert into public.stores(id,name) values('20000000-0000-0000-0000-000000000391','Return fixture');
insert into public.store_members(store_id,user_id,role) values('20000000-0000-0000-0000-000000000391','10000000-0000-0000-0000-000000000391','gestor');
insert into pitacco_private.ifood_merchants(merchant_id,store_id,test_only,enabled) values('60000000-0000-0000-0000-000000000391','20000000-0000-0000-0000-000000000391',true,true);
insert into pitacco_private.ifood_shipping_external_tests(quote_id,store_id,merchant_id,latitude,longitude,amount,expires_at,state,external_id) values('80000000-0000-0000-0000-000000000391','20000000-0000-0000-0000-000000000391','60000000-0000-0000-0000-000000000391',-22,-43,9,now()+interval '10 minutes','submitted','70000000-0000-0000-0000-000000000391');
do $test$
declare s uuid:='20000000-0000-0000-0000-000000000391';a uuid:='10000000-0000-0000-0000-000000000391';m uuid:='60000000-0000-0000-0000-000000000391';e uuid:='70000000-0000-0000-0000-000000000391';j jsonb;
begin
 perform public.pitacco_ifood_shipping_test_return_event(gen_random_uuid(),m,e,'DELIVERY_RETURNING_TO_ORIGIN',clock_timestamp());
 begin perform public.pitacco_ifood_shipping_external_return_receipt(s,a,e,'damaged',true);raise exception 'TEST FAILURE received before return';exception when object_not_in_prerequisite_state then null;end;
 perform public.pitacco_ifood_shipping_test_return_event(gen_random_uuid(),m,e,'DELIVERY_RETURNED_TO_ORIGIN',clock_timestamp());
 begin perform public.pitacco_ifood_shipping_external_return_receipt(s,null,e,'damaged',true);raise exception 'TEST FAILURE unidentified actor';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_ifood_shipping_external_return_receipt(s,a,e,'damaged',false);raise exception 'TEST FAILURE unconfirmed receipt';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_ifood_shipping_external_return_receipt(s,a,e,'damaged',true);
 assert j->>'received'='true' and j->>'allow_new_dispatch'='false';
 assert j=public.pitacco_ifood_shipping_external_return_receipt(s,a,e,'damaged',true);
 begin perform public.pitacco_ifood_shipping_external_return_receipt(s,a,e,'apparently_intact',true);raise exception 'TEST FAILURE overwrite';exception when object_not_in_prerequisite_state then null;end;
 j:=public.pitacco_ifood_shipping_external_cancel_pre_pickup(s,a,e,'status');
 assert j->>'return_state'='returned' and j->'return_receipt'->>'received'='true' and j->>'pre_pickup_eligible'='false' and j->>'allow_new_dispatch'='false';
 assert not has_function_privilege('authenticated','public.pitacco_ifood_shipping_external_return_receipt(uuid,uuid,uuid,text,boolean)','execute');
end $test$;
insert into auth.users(id,email,email_confirmed_at) values('10000000-0000-0000-0000-000000000392','evidence-392@example.invalid',now());
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('10000000-0000-0000-0000-000000000392',sha256(convert_to('evidence-10000000-0000-0000-0000-000000000392','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000392',true);
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"10000000-0000-0000-0000-000000000392"}',true);
set local role authenticated;
do $test$ declare j jsonb;v jsonb;begin
 j:=public.pitacco_owner_delivery_sandbox_evidence('ifood-shipping');
 select value into v from jsonb_array_elements(j) where value->>'scenario_id'='80000000-0000-0000-0000-000000000391';
 assert v is not null and v->>'dispatch_recorded'='false' and v->>'tracking_recorded'='false' and v->>'cancellation_recorded'='false';
 assert v->'credential_revision'='null'::jsonb and not v?'quoted_at';
end $test$;
reset role;
rollback;
