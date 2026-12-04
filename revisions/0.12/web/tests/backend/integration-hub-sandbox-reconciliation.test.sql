begin;
insert into auth.users(id,email,email_confirmed_at) values('bb100000-0000-0000-0000-000000000001','reconcile-fixture@example.invalid',now());
-- The shared CI fixture creates the signed session on user insertion.
insert into auth.sessions(id,user_id) values('bb100000-0000-0000-0000-000000000001','bb100000-0000-0000-0000-000000000001') on conflict (id) do nothing;
insert into public.stores(id,name) values('bb200000-0000-0000-0000-000000000001','Sandbox reconciliation');
insert into public.store_members(store_id,user_id,role) values('bb200000-0000-0000-0000-000000000001','bb100000-0000-0000-0000-000000000001','gestor');
select set_config('request.jwt.claim.sub','bb100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"sub":"bb100000-0000-0000-0000-000000000001","role":"authenticated","session_id":"bb100000-0000-0000-0000-000000000001"}',true);
select public.pitacco_merchant_confirm_plan_change('bb200000-0000-0000-0000-000000000001','free','2026-11-24-v4');
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values('bb300000-0000-0000-0000-000000000001','bb200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','ready','{}');
insert into pitacco_private.integration_lalamove_merchant_setup(store_id,environment,account_fingerprint,receiver_id,credential_revision,city_count,receiver_enabled,webhook_verified) values('bb200000-0000-0000-0000-000000000001','sandbox',repeat('a',64),'bb400000-0000-0000-0000-000000000001',1,1,true,true);
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('lalamove','sandbox','bb200000-0000-0000-0000-000000000001',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
insert into pitacco_private.integration_hub_quote(id,store_id,order_id,provider,environment,account_reference,credential_revision,connection_revision,release_revision,route_revision,order_fingerprint,route_meters,provider_quote,external_reference,vehicle,fee_cents,quoted_at,expires_at) values('bb500000-0000-0000-0000-000000000001','bb200000-0000-0000-0000-000000000001','bb300000-0000-0000-0000-000000000001','lalamove','sandbox',repeat('a',64),1,1,1,1,repeat('b',64),2500,'fixture_quote','fixture_order','moto',900,now(),now()+interval '5 minutes');
insert into pitacco_private.integration_hub_dispatch(id,quote_id,store_id,order_id,actor_id,environment,provider,fee_cents,state,provider_reference) values('bb600000-0000-0000-0000-000000000001','bb500000-0000-0000-0000-000000000001','bb200000-0000-0000-0000-000000000001','bb300000-0000-0000-0000-000000000001','bb100000-0000-0000-0000-000000000001','sandbox','lalamove',900,'submitted','123');
set local role service_role;
do $test$ declare r uuid:='bb400000-0000-0000-0000-000000000001';d uuid:='bb600000-0000-0000-0000-000000000001';j jsonb;l uuid;begin
 perform public.pitacco_lalamove_merchant_inbox_record(r,'sandbox',1,repeat('c',64),'999','123','COMPLETED',now());
 assert public.pitacco_delivery_hub_sandbox_reconcile_claim() is null,'replacement not adopted';
 perform public.pitacco_lalamove_merchant_inbox_record(r,'sandbox',1,repeat('d',64),'123',null,'COMPLETED',now());
 j:=public.pitacco_delivery_hub_sandbox_reconcile_claim();
 assert j->>'dispatch_id'=d::text and j->>'provider_reference'='123';
 l:=(j->>'lease_id')::uuid;
 assert public.pitacco_delivery_hub_sandbox_reconcile_claim() is null,'concurrent read forbidden';
 assert public.pitacco_delivery_hub_sandbox_reconcile_finish(d,gen_random_uuid(),'delivered','moto')->>'committed'='false';
 j:=public.pitacco_delivery_hub_sandbox_reconcile_finish(d,l,'courier_on_way','moto');
 assert j->>'reconciled'='true';
 assert public.pitacco_delivery_hub_sandbox_reconcile_finish(d,l,'delivered','moto')->>'committed'='false';
end $test$;
reset role;
do $test$ begin
 assert (select snapshot->>'state'='courier_on_way' from pitacco_private.integration_hub_sandbox_snapshot where dispatch_id='bb600000-0000-0000-0000-000000000001');
 assert (select status='accepted' from public.orders where id='bb300000-0000-0000-0000-000000000001');
 assert not exists(select 1 from pitacco_private.integration_partner_order_card where order_id='bb300000-0000-0000-0000-000000000001');
 assert (select count(*) from pitacco_private.integration_lalamove_merchant_inbox where receiver_id='bb400000-0000-0000-0000-000000000001' and state='reconciled')=1;
 assert not has_function_privilege('authenticated','public.pitacco_delivery_hub_sandbox_reconcile_claim()','execute');
end $test$;
-- Exercise the persisted one-use cancellation permit without provider I/O.
insert into pitacco_private.integration_hub_sandbox_fixture(quote_id,contact_fingerprint,approved_until) values('bb500000-0000-0000-0000-000000000001',repeat('e',64),clock_timestamp()+interval '10 minutes');
do $test$ declare s uuid:='bb200000-0000-0000-0000-000000000001';o uuid:='bb300000-0000-0000-0000-000000000001';d uuid:='bb600000-0000-0000-0000-000000000001';j jsonb;k jsonb;
begin
 assert not has_function_privilege('authenticated','pitacco_private.integration_hub_sandbox_cancel_request(uuid,uuid,uuid,boolean,boolean)','execute');
 assert not has_function_privilege('authenticated','public.pitacco_delivery_hub_sandbox_cancel_begin(uuid,jsonb)','execute');
 begin perform pitacco_private.integration_hub_sandbox_cancel_request(s,o,d,false,true);raise exception 'TEST FAILURE fee not confirmed';exception when invalid_parameter_value then null;end;
 begin perform pitacco_private.integration_hub_sandbox_cancel_request(s,o,d,true,false);raise exception 'TEST FAILURE custody not confirmed';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_owner_delivery_sandbox_cancel_authorize(s,'lalamove','bb500000-0000-0000-0000-000000000001',true,true);raise exception 'nonowner cancel';exception when insufficient_privilege then null;end;
 j:=pitacco_private.integration_hub_sandbox_cancel_request(s,o,d,true,true);
 k:=pitacco_private.integration_hub_sandbox_cancel_request(s,o,d,true,true);
 assert j=k and j->>'state'='awaiting_review';
 perform set_config('pitacco.cancel_test_intent',j->>'intentId',true);
end $test$;
-- The same service call cannot use an expired manager session or disabled receiver.
update auth.sessions set not_after=now()-interval '1 minute' where id='bb100000-0000-0000-0000-000000000001';
set local role service_role;
do $test$ begin
 assert public.pitacco_delivery_hub_sandbox_cancel_context(current_setting('pitacco.cancel_test_intent')::uuid) is null;
 begin perform public.pitacco_delivery_hub_sandbox_cancel_begin(current_setting('pitacco.cancel_test_intent')::uuid,'{}');raise exception 'TEST FAILURE expired session';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update auth.sessions set not_after=null where id='bb100000-0000-0000-0000-000000000001';
update pitacco_private.integration_lalamove_merchant_setup set receiver_enabled=false where receiver_id='bb400000-0000-0000-0000-000000000001';
set local role service_role;
do $test$ begin
 assert public.pitacco_delivery_hub_sandbox_cancel_context(current_setting('pitacco.cancel_test_intent')::uuid) is null;
 begin perform public.pitacco_delivery_hub_sandbox_cancel_begin(current_setting('pitacco.cancel_test_intent')::uuid,'{}');raise exception 'TEST FAILURE disabled receiver';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update pitacco_private.integration_lalamove_merchant_setup set receiver_enabled=true where receiver_id='bb400000-0000-0000-0000-000000000001';
set local role service_role;
do $test$ declare i uuid:=current_setting('pitacco.cancel_test_intent')::uuid;j jsonb;p uuid;preflight jsonb:=jsonb_build_object('provider','lalamove','providerOrderId','123','accountReference',repeat('a',64),'credentialRevision',1,'status','assigned','environment','sandbox','custody','store','custodyVerified',true,'bindingVerified',true);
begin
 begin perform public.pitacco_delivery_hub_sandbox_cancel_begin(i,preflight||'{"status":"collected"}'::jsonb);raise exception 'TEST FAILURE collected';exception when object_not_in_prerequisite_state then null;end;
 begin perform public.pitacco_delivery_hub_sandbox_cancel_begin(i,preflight||'{"providerOrderId":"999"}'::jsonb);raise exception 'TEST FAILURE wrong order';exception when object_not_in_prerequisite_state then null;end;
 j:=public.pitacco_delivery_hub_sandbox_cancel_begin(i,preflight);p:=(j->>'permitId')::uuid;
 assert j->>'status'='assigned' and j->>'state'='sending';
 begin perform public.pitacco_delivery_hub_sandbox_cancel_begin(i,preflight);raise exception 'TEST FAILURE permit reused';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_delivery_hub_sandbox_cancel_finish(i,gen_random_uuid(),'cancellation_requested');raise exception 'TEST FAILURE invalid permit';exception when insufficient_privilege then null;end;
 j:=public.pitacco_delivery_hub_sandbox_cancel_finish(i,p,'uncertain');
 assert j->>'committed'='true' and j->>'allowNewDispatch'='false';
 assert j=public.pitacco_delivery_hub_sandbox_cancel_finish(i,p,'uncertain');
 begin perform public.pitacco_delivery_hub_sandbox_cancel_finish(i,p,'cancellation_requested');raise exception 'TEST FAILURE conflicting finish';exception when object_not_in_prerequisite_state then null;end;
end $test$;
reset role;
do $test$ begin
 assert (select state='submitted' from pitacco_private.integration_hub_dispatch where id='bb600000-0000-0000-0000-000000000001');
 assert (select status='accepted' and gross=20 from public.orders where id='bb300000-0000-0000-0000-000000000001');
end $test$;
-- A cancellation request or ambiguous response alone cannot release the slot.
do $test$ declare i uuid:=current_setting('pitacco.cancel_test_intent')::uuid;
begin
 assert not has_function_privilege('authenticated','pitacco_private.integration_hub_sandbox_cancel_release(uuid,text,boolean,boolean,boolean)','execute');
 begin perform pitacco_private.integration_hub_sandbox_cancel_release(i,'fixture_review',true,true,true);raise exception 'TEST FAILURE no provider confirmation';exception when object_not_in_prerequisite_state then null;end;
end $test$;
set local role service_role;
do $test$ declare d uuid:='bb600000-0000-0000-0000-000000000001';j jsonb;l uuid;
begin
 perform public.pitacco_lalamove_merchant_inbox_record('bb400000-0000-0000-0000-000000000001','sandbox',1,repeat('f',64),'123',null,'CANCELED',clock_timestamp());
 j:=public.pitacco_delivery_hub_sandbox_reconcile_claim();l:=(j->>'lease_id')::uuid;
 assert l is not null;
 assert public.pitacco_delivery_hub_sandbox_reconcile_finish_v2(d,gen_random_uuid(),'attention','moto',true)->>'committed'='false';
 assert public.pitacco_delivery_hub_sandbox_reconcile_finish_v2(d,l,'attention','moto',true)->>'reconciled'='true';
end $test$;
reset role;
do $test$ declare i uuid:=current_setting('pitacco.cancel_test_intent')::uuid;j jsonb;
begin
 assert (select state='submitted' from pitacco_private.integration_hub_dispatch where id='bb600000-0000-0000-0000-000000000001');
 begin perform pitacco_private.integration_hub_sandbox_cancel_release(i,'fixture_review',true,true,false);raise exception 'TEST FAILURE unresolved charges';exception when invalid_parameter_value then null;end;
 begin perform pitacco_private.integration_hub_sandbox_cancel_release(i,'fixture_review',true,false,true);raise exception 'TEST FAILURE open replacement';exception when invalid_parameter_value then null;end;
 begin perform pitacco_private.integration_hub_sandbox_cancel_release(i,'fixture_review',true,true,true);raise exception 'TEST FAILURE no financial record';exception when object_not_in_prerequisite_state then null;end;
 begin perform pitacco_private.integration_hub_sandbox_cancel_finance_record(i,null,repeat('a',64),true);raise exception 'TEST FAILURE unknown amount';exception when invalid_parameter_value then null;end;
 begin perform pitacco_private.integration_hub_sandbox_cancel_finance_record(i,0,repeat('a',64),false);raise exception 'TEST FAILURE unconfirmed zero';exception when invalid_parameter_value then null;end;
 j:=pitacco_private.integration_hub_sandbox_cancel_finance_record(i,0,repeat('a',64),true);
 assert j->>'final_cost_cents'='0' and j->>'allowNewDispatch'='false';
 assert j=pitacco_private.integration_hub_sandbox_cancel_finance_record(i,0,repeat('a',64),true);
 begin perform pitacco_private.integration_hub_sandbox_cancel_finance_record(i,500,repeat('b',64),true);raise exception 'TEST FAILURE overwrite';exception when object_not_in_prerequisite_state then null;end;
 assert not has_function_privilege('authenticated','pitacco_private.integration_hub_sandbox_cancel_finance_record(uuid,bigint,text,boolean)','execute');
 assert (select state='submitted' from pitacco_private.integration_hub_dispatch where id='bb600000-0000-0000-0000-000000000001');
 j:=pitacco_private.integration_hub_sandbox_cancel_release(i,'fixture_review',true,true,true);
 assert j->>'allowNewDispatch'='true' and j->>'environment'='sandbox';
 assert j=pitacco_private.integration_hub_sandbox_cancel_release(i,'fixture_review',true,true,true);
 assert (select state='released' from pitacco_private.integration_hub_dispatch where id='bb600000-0000-0000-0000-000000000001');
 assert (select status='accepted' and gross=20 from public.orders where id='bb300000-0000-0000-0000-000000000001');
end $test$;
-- Reuse exactly the same sandbox records; owners only, even a store manager
-- cannot read this global historical projection.
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_owner_delivery_sandbox_evidence('lalamove');raise exception 'TEST FAILURE manager read';exception when insufficient_privilege then null;end;
end $test$;
reset role;
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('bb100000-0000-0000-0000-000000000001',sha256(convert_to('sandbox-evidence-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"bb100000-0000-0000-0000-000000000001"}',true);
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_owner_delivery_sandbox_evidence('lalamove');raise exception 'TEST FAILURE MFA bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"bb100000-0000-0000-0000-000000000001"}',true);
do $test$ declare j jsonb;begin
 j:=public.pitacco_owner_delivery_sandbox_evidence('lalamove');
 assert jsonb_array_length(j)=1;
 assert j->0->>'scenario_id'='bb500000-0000-0000-0000-000000000001';
 assert j->0->>'dispatch_recorded'='false','synthetic row without send permit is not dispatch evidence';
 assert j->0->>'reservation_state'='released' and j->0?'scenario_window_open' and j->0?'approval_expires_at';
 assert j->0->>'tracking_recorded'='false' and j->0->>'cancellation_recorded'='false';
 assert not (j->0 ?| array['account_reference','provider_reference','contact_fingerprint','evidence_hash']);
 assert public.pitacco_owner_delivery_sandbox_evidence('uber-direct')='[]'::jsonb;
end $test$;
reset role;
do $test$ begin
 assert not has_function_privilege('anon','public.pitacco_owner_delivery_sandbox_evidence(text)','execute');
end $test$;
rollback;
