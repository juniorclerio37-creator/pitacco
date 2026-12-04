begin;
insert into auth.users(id,email,email_confirmed_at) values('ae100000-0000-0000-0000-000000000001','registration@example.invalid',now());
insert into auth.sessions(id,user_id) values('ae100000-0000-0000-0000-000000000001','ae100000-0000-0000-0000-000000000001') on conflict do nothing;
insert into public.stores(id,name) values('ae200000-0000-0000-0000-000000000001','Registration A'),('ae200000-0000-0000-0000-000000000002','Registration B');
insert into public.store_members(store_id,user_id,role) values('ae200000-0000-0000-0000-000000000001','ae100000-0000-0000-0000-000000000001','gestor');
-- Rehearse sandbox webhook setup before any commercial release.
update pitacco_private.integration_provider_release set connector_ready=false,production_approved=false,platform_enabled=false where provider='lalamove';
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('ae100000-0000-0000-0000-000000000001',sha256(convert_to('webhook-test-owner-lalamove','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
insert into pitacco_private.integration_lalamove_merchant_setup(store_id,environment,account_fingerprint,receiver_id,credential_revision,city_count) values
 ('ae200000-0000-0000-0000-000000000001','sandbox',repeat('a',64),'ae300000-0000-0000-0000-000000000001',1,1),
 ('ae200000-0000-0000-0000-000000000001','production',repeat('b',64),'ae300000-0000-0000-0000-000000000002',1,1);
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values
 ('lalamove','sandbox','ae200000-0000-0000-0000-000000000001',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
set local role authenticated;
select set_config('request.jwt.claim.sub','ae100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"ae100000-0000-0000-0000-000000000001","role":"authenticated"}',true);
do $test$ begin
 assert public.pitacco_lalamove_webhook_registration_status('ae200000-0000-0000-0000-000000000001','sandbox')->>'can_register'='false';
 begin perform public.pitacco_lalamove_webhook_registration_claim('ae200000-0000-0000-0000-000000000001',1,true);raise exception 'MFA bypass';exception when object_not_in_prerequisite_state then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"ae100000-0000-0000-0000-000000000001","role":"authenticated"}',true);
do $test$ declare s uuid:='ae200000-0000-0000-0000-000000000001';j jsonb;begin
 assert public.pitacco_lalamove_webhook_registration_status(s,'production')->>'can_register'='false';
 assert public.pitacco_lalamove_webhook_registration_status(s,'sandbox')->>'can_register'='true';
 begin perform public.pitacco_lalamove_webhook_registration_claim(s,1,false);raise exception 'missing consent accepted';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_lalamove_webhook_registration_claim('ae200000-0000-0000-0000-000000000002',1,true);raise exception 'cross store claim';exception when insufficient_privilege then null;end;
 j:=public.pitacco_lalamove_webhook_registration_claim(s,1,true);
 perform set_config('pitacco.test_reg_claim',j->>'claim',true);
 assert j->>'receiver_id'='ae300000-0000-0000-0000-000000000001';
 assert not (j ? 'envelope');
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='ae200000-0000-0000-0000-000000000001';r uuid:='ae300000-0000-0000-0000-000000000001';c uuid:=current_setting('pitacco.test_reg_claim')::uuid;j jsonb;begin
 assert public.pitacco_lalamove_merchant_receiver_context(r,'sandbox') is null;
 j:=public.pitacco_lalamove_webhook_registration_begin(s,c);
 assert j->>'environment'='sandbox' and j->>'receiver_id'=r::text and j ? 'envelope';
 assert (j->>'handshake_until')::bigint>extract(epoch from clock_timestamp())*1000;
 assert public.pitacco_lalamove_merchant_receiver_context(r,'sandbox')->>'handshake_until' is not null;
 begin perform public.pitacco_lalamove_webhook_registration_begin(s,c);raise exception 'replay begin';exception when insufficient_privilege then null;end;
 j:=public.pitacco_lalamove_webhook_registration_finish(s,c,true);
 assert j->>'registration_state'='registered' and j->>'events_verified'='false' and j->>'dispatch_enabled'='false';
 assert public.pitacco_lalamove_merchant_receiver_context(r,'sandbox')->>'handshake_until' is null;
 begin perform public.pitacco_lalamove_webhook_registration_finish(s,c,true);raise exception 'replay finish';exception when object_not_in_prerequisite_state then null;end;
end $test$;
reset role;
set local role authenticated;
do $test$ declare s uuid:='ae200000-0000-0000-0000-000000000001';j jsonb;begin
 j:=public.pitacco_lalamove_webhook_registration_status(s,'sandbox');
 assert j->>'registration_state'='registered' and j->>'can_register'='false' and j->>'events_verified'='false';
 begin perform public.pitacco_lalamove_webhook_registration_claim(s,1,true);raise exception 'duplicate registration';exception when object_not_in_prerequisite_state then null;end;
end $test$;
reset role;
do $test$ begin
 assert not has_function_privilege('authenticated','public.pitacco_lalamove_webhook_registration_begin(uuid,uuid)','execute');
 assert not has_function_privilege('authenticated','public.pitacco_lalamove_webhook_registration_finish(uuid,uuid,boolean)','execute');
end $test$;
do $test$ begin
 assert (select not connector_ready and not production_approved and not platform_enabled from pitacco_private.integration_provider_release where provider='lalamove');
 assert not exists(select 1 from pitacco_private.integration_store_connection where store_id='ae200000-0000-0000-0000-000000000001' and provider='lalamove');
end $test$;
rollback;
