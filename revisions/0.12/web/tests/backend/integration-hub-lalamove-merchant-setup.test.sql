begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('ac100000-0000-0000-0000-000000000001','lala-manager-a@example.invalid',now()),
 ('ac100000-0000-0000-0000-000000000002','lala-manager-b@example.invalid',now());
insert into auth.sessions(id,user_id) values
 ('ac100000-0000-0000-0000-000000000001','ac100000-0000-0000-0000-000000000001'),
 ('ac100000-0000-0000-0000-000000000002','ac100000-0000-0000-0000-000000000002') on conflict do nothing;
insert into public.stores(id,name) values ('ac200000-0000-0000-0000-000000000001','Lalamove fixture A'),('ac200000-0000-0000-0000-000000000002','Lalamove fixture B');
insert into public.store_members(store_id,user_id,role) values
 ('ac200000-0000-0000-0000-000000000001','ac100000-0000-0000-0000-000000000001','gestor'),
 ('ac200000-0000-0000-0000-000000000002','ac100000-0000-0000-0000-000000000002','gestor');
update pitacco_private.integration_provider_release set connector_ready=true,production_approved=true,platform_enabled=true where provider='lalamove';
set local role authenticated;
select set_config('request.jwt.claim.sub','ac100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"session_id":"ac100000-0000-0000-0000-000000000001","role":"authenticated"}',true);
do $test$ declare s uuid:='ac200000-0000-0000-0000-000000000001';j jsonb;
begin
 j:=public.pitacco_lalamove_merchant_setup_status(s,'production');
 assert j->>'configured'='false' and j->>'setup_available'='true';
 begin perform public.pitacco_lalamove_merchant_setup_claim('ac200000-0000-0000-0000-000000000002','production',0);raise exception 'cross-store claim accepted';exception when insufficient_privilege then null;end;
 j:=public.pitacco_lalamove_merchant_setup_claim(s,'production',0);
 perform set_config('pitacco.test_lala_claim_a',j->>'claim',true);
 assert j->>'environment'='production' and j->>'revision'='1';
 begin perform public.pitacco_lalamove_merchant_setup_claim(s,'production',0);raise exception 'rate limit bypass';exception when object_not_in_prerequisite_state then null;end;
 j:=public.pitacco_lalamove_merchant_setup_claim(s,'sandbox',0);
 perform set_config('pitacco.test_lala_claim_sandbox',j->>'claim',true);
 assert j->>'environment'='sandbox';
end $test$;
select set_config('request.jwt.claim.sub','ac100000-0000-0000-0000-000000000002',true);
select set_config('request.jwt.claims','{"session_id":"ac100000-0000-0000-0000-000000000002","role":"authenticated"}',true);
do $test$ declare j jsonb;begin
 j:=public.pitacco_lalamove_merchant_setup_claim('ac200000-0000-0000-0000-000000000002','production',0);
 perform set_config('pitacco.test_lala_claim_b',j->>'claim',true);
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='ac200000-0000-0000-0000-000000000001';b uuid:='ac200000-0000-0000-0000-000000000002';c uuid:=current_setting('pitacco.test_lala_claim_a')::uuid;j jsonb;
begin
 begin perform public.pitacco_lalamove_merchant_setup_commit(c,s,'sandbox',repeat('a',64),1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'wrong environment accepted';exception when insufficient_privilege then null;end;
 j:=public.pitacco_lalamove_merchant_setup_commit(c,s,'production',repeat('a',64),1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
 assert j->>'configured'='true' and j->>'dispatch_enabled'='false' and j->>'webhook_verified'='false';
 begin perform public.pitacco_lalamove_merchant_setup_commit(c,s,'production',repeat('a',64),1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'replay accepted';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_lalamove_merchant_setup_commit(current_setting('pitacco.test_lala_claim_b')::uuid,b,'production',repeat('a',64),1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'duplicate account accepted';exception when unique_violation then null;end;
 j:=public.pitacco_lalamove_merchant_setup_commit(current_setting('pitacco.test_lala_claim_sandbox')::uuid,s,'sandbox',repeat('b',64),1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
 assert j->>'configured'='true';
end $test$;
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','ac100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"session_id":"ac100000-0000-0000-0000-000000000001","role":"authenticated"}',true);
do $test$ declare s uuid:='ac200000-0000-0000-0000-000000000001';j jsonb;begin
 j:=public.pitacco_lalamove_merchant_setup_status(s,'production');
 assert j->>'configured'='true' and j->>'revision'='1' and j->>'dispatch_enabled'='false';
 assert not (j ? 'ciphertext') and not (j ? 'account_fingerprint');
 assert public.pitacco_merchant_integration_capabilities(s)='[]'::jsonb;
end $test$;
reset role;
update auth.sessions set not_after=now()-interval '1 second' where id='ac100000-0000-0000-0000-000000000001';
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_lalamove_merchant_setup_status('ac200000-0000-0000-0000-000000000001','production');raise exception 'expired session accepted';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert not has_table_privilege('authenticated','pitacco_private.integration_lalamove_merchant_setup','select');
 assert not has_function_privilege('authenticated','public.pitacco_lalamove_merchant_setup_commit(uuid,uuid,text,text,integer,text,text,text)','execute');
 assert (select count(*)=2 from pitacco_private.integration_credential_vault where provider='lalamove' and store_id='ac200000-0000-0000-0000-000000000001');
end $test$;
-- Separate pre-release enrollment, using a fresh fixture account.
insert into auth.users(id,email,email_confirmed_at) values('ac100000-0000-0000-0000-000000000003','sandbox-owner@example.invalid',now());
insert into auth.sessions(id,user_id) values('ac100000-0000-0000-0000-000000000003','ac100000-0000-0000-0000-000000000003') on conflict do nothing;
insert into public.stores(id,name) values('ac200000-0000-0000-0000-000000000003','Sandbox owner fixture');
insert into public.store_members(store_id,user_id,role) values('ac200000-0000-0000-0000-000000000003','ac100000-0000-0000-0000-000000000003','gestor');
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('ac100000-0000-0000-0000-000000000003',sha256(convert_to('sandbox-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
update pitacco_private.integration_provider_release set connector_ready=false,production_approved=false,platform_enabled=false where provider='lalamove';
select set_config('request.jwt.claim.sub','ac100000-0000-0000-0000-000000000003',true);
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"ac100000-0000-0000-0000-000000000003"}',true);
set local role authenticated;
do $test$ declare s uuid:='ac200000-0000-0000-0000-000000000003';begin
 assert public.pitacco_lalamove_merchant_setup_status(s,'sandbox')->>'setup_available'='false';
 begin perform public.pitacco_lalamove_merchant_setup_claim(s,'sandbox',0);raise exception 'MFA bypass';exception when object_not_in_prerequisite_state then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"ac100000-0000-0000-0000-000000000003"}',true);
do $test$ declare s uuid:='ac200000-0000-0000-0000-000000000003';j jsonb;begin
 assert public.pitacco_lalamove_merchant_setup_status(s,'sandbox')->>'setup_available'='true';
 assert public.pitacco_lalamove_merchant_setup_status(s,'production')->>'setup_available'='false';
 begin perform public.pitacco_lalamove_merchant_setup_claim(s,'production',0);raise exception 'production bypass';exception when object_not_in_prerequisite_state then null;end;
 j:=public.pitacco_lalamove_merchant_setup_claim(s,'sandbox',0);
 perform set_config('test.pre_release_lala_claim',j->>'claim',true);
end $test$;
reset role;
set local role service_role;
do $test$ declare j jsonb;begin
 j:=public.pitacco_lalamove_merchant_setup_commit(current_setting('test.pre_release_lala_claim')::uuid,'ac200000-0000-0000-0000-000000000003','sandbox',repeat('c',64),1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
 assert j->>'configured'='true' and j->>'dispatch_enabled'='false';
end $test$;
reset role;
do $test$ begin
 assert not (select platform_enabled from pitacco_private.integration_provider_release where provider='lalamove');
 assert not exists(select 1 from pitacco_private.integration_store_connection where store_id='ac200000-0000-0000-0000-000000000003');
end $test$;
rollback;
