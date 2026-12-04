begin;
insert into auth.users(id,email,email_confirmed_at) values('ba100000-0000-0000-0000-000000000001','uber-inbox@example.invalid',now());
insert into auth.sessions(id,user_id) values('ba100000-0000-0000-0000-000000000001','ba100000-0000-0000-0000-000000000001') on conflict do nothing;
insert into public.stores(id,name) values('ba200000-0000-0000-0000-000000000001','Uber webhook A'),('ba200000-0000-0000-0000-000000000002','Uber webhook B');
insert into public.store_members(store_id,user_id,role) values('ba200000-0000-0000-0000-000000000001','ba100000-0000-0000-0000-000000000001','gestor');
-- Rehearse sandbox webhook setup before any commercial release.
update pitacco_private.integration_provider_release set connector_ready=false,production_approved=false,platform_enabled=false where provider='uber-direct';
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('ba100000-0000-0000-0000-000000000001',sha256(convert_to('webhook-test-owner-uber-direct','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
insert into pitacco_private.integration_uber_merchant_setup(store_id,environment,customer_id,client_fingerprint,credential_revision,receiver_id) values
 ('ba200000-0000-0000-0000-000000000001','sandbox','ba300000-0000-0000-0000-000000000001',repeat('a',64),1,'ba400000-0000-0000-0000-000000000001'),
 ('ba200000-0000-0000-0000-000000000002','sandbox','ba300000-0000-0000-0000-000000000002',repeat('b',64),1,'ba400000-0000-0000-0000-000000000002');
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values
 ('uber-direct','sandbox','ba200000-0000-0000-0000-000000000001',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA'),
 ('uber-direct','sandbox','ba200000-0000-0000-0000-000000000002',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
set local role authenticated;
select set_config('request.jwt.claim.sub','ba100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"ba100000-0000-0000-0000-000000000001","role":"authenticated"}',true);
do $test$ begin
 assert public.pitacco_uber_merchant_webhook_status('ba200000-0000-0000-0000-000000000001','sandbox')->>'can_enable'='false';
 begin perform public.pitacco_uber_merchant_webhook_enable('ba200000-0000-0000-0000-000000000001',1,true);raise exception 'MFA bypass';exception when object_not_in_prerequisite_state then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"ba100000-0000-0000-0000-000000000001","role":"authenticated"}',true);
do $test$ declare s uuid:='ba200000-0000-0000-0000-000000000001';j jsonb;begin
 j:=public.pitacco_uber_merchant_webhook_status(s,'sandbox');
 assert j->>'can_enable'='true' and j->>'receiver_enabled'='false' and j->>'callback_url' is null;
 begin perform public.pitacco_uber_merchant_webhook_enable(s,1,false);raise exception 'consent bypass';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_uber_merchant_webhook_enable('ba200000-0000-0000-0000-000000000002',1,true);raise exception 'cross-store enable';exception when insufficient_privilege then null;end;
 j:=public.pitacco_uber_merchant_webhook_enable(s,1,true);
 assert j->>'receiver_enabled'='true' and j->>'events_verified'='false' and j->>'dispatch_enabled'='false';
 assert j->>'callback_url'='https://pitacco.com.br/api/integrations/webhooks/uber-direct/sandbox/ba400000-0000-0000-0000-000000000001';
 assert not (j ? 'envelope');
end $test$;
reset role;
set local role service_role;
do $test$ declare r uuid:='ba400000-0000-0000-0000-000000000001';b uuid:='ba400000-0000-0000-0000-000000000002';c uuid:='ba300000-0000-0000-0000-000000000001';j jsonb;begin
 assert public.pitacco_uber_merchant_receiver_context(r,'sandbox')->>'customer_id'=c::text;
 assert public.pitacco_uber_merchant_receiver_context(r,'production') is null;
 assert public.pitacco_uber_merchant_receiver_context(b,'sandbox') is null;
 begin perform public.pitacco_uber_merchant_inbox_record(r,'sandbox',1,'ba300000-0000-0000-0000-000000000002','evt_fixture','del_fixture',null,'pickup',now());raise exception 'foreign customer';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_uber_merchant_inbox_record(r,'sandbox',2,c,'evt_fixture','del_fixture',null,'pickup',now());raise exception 'stale revision';exception when insufficient_privilege then null;end;
 j:=public.pitacco_uber_merchant_inbox_record(r,'sandbox',1,c,'evt_fixture','del_fixture',null,'pickup',now());
 assert j->>'recorded'='true' and j->>'duplicate'='false';
 j:=public.pitacco_uber_merchant_inbox_record(r,'sandbox',1,c,'evt_fixture','del_fixture',null,'pickup',now());
 assert j->>'duplicate'='true';
end $test$;
reset role;
set local role authenticated;
do $test$ declare j jsonb;begin
 j:=public.pitacco_uber_merchant_webhook_status('ba200000-0000-0000-0000-000000000001','sandbox');
 assert j->>'events_verified'='true' and j->>'dispatch_enabled'='false';
end $test$;
reset role;
update pitacco_private.integration_credential_vault set revoked_at=now() where store_id='ba200000-0000-0000-0000-000000000001' and provider='uber-direct';
set local role service_role;
do $test$ begin
 assert public.pitacco_uber_merchant_receiver_context('ba400000-0000-0000-0000-000000000001','sandbox') is null;
end $test$;
reset role;
do $test$ begin
 assert (select count(*) from pitacco_private.integration_uber_merchant_inbox where receiver_id='ba400000-0000-0000-0000-000000000001')=1;
 assert not has_table_privilege('authenticated','pitacco_private.integration_uber_merchant_inbox','select');
 assert not has_function_privilege('authenticated','public.pitacco_uber_merchant_receiver_context(uuid,text)','execute');
end $test$;
do $test$ begin
 assert (select not connector_ready and not production_approved and not platform_enabled from pitacco_private.integration_provider_release where provider='uber-direct');
 assert not exists(select 1 from pitacco_private.integration_store_connection where store_id='ba200000-0000-0000-0000-000000000001' and provider='uber-direct');
end $test$;
rollback;
