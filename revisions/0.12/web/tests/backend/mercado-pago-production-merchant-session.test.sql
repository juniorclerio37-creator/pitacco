begin;
insert into auth.users(id,email,email_confirmed_at) values('fe710000-0000-0000-0000-000000000001','mp-production-owner@example.invalid',now());
insert into auth.sessions(id,user_id) values('fe710000-0000-0000-0000-000000000001','fe710000-0000-0000-0000-000000000001') on conflict do nothing;
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('fe710000-0000-0000-0000-000000000001',sha256(convert_to('mp-production-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
insert into public.stores(id,name) values('fe720000-0000-0000-0000-000000000001','Pilot fixture'),('fe720000-0000-0000-0000-000000000002','Other fixture');
insert into public.store_members(store_id,user_id,role) values('fe720000-0000-0000-0000-000000000001','fe710000-0000-0000-0000-000000000001','gestor'),('fe720000-0000-0000-0000-000000000002','fe710000-0000-0000-0000-000000000001','gestor');
select set_config('request.jwt.claim.sub','fe710000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"fe710000-0000-0000-0000-000000000001"}',true);
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_mp_production_oauth_authorize('fe720000-0000-0000-0000-000000000001');raise exception 'default enabled';exception when insufficient_privilege then null;end;
end $test$;
reset role;
insert into pitacco_private.mp_production_pilot(store_id,expected_merchant_user_id,enabled) values('fe720000-0000-0000-0000-000000000001',null,true);
insert into pitacco_private.integration_credential_vault(provider,environment,revision,key_id,iv,ciphertext) values('mercado-pago','production',1,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
set local role authenticated;
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"fe710000-0000-0000-0000-000000000001"}',true);
do $test$ begin
 assert public.pitacco_mp_production_oauth_authorize('fe720000-0000-0000-0000-000000000001')->>'actor'='fe710000-0000-0000-0000-000000000001';
 begin perform public.pitacco_owner_integration_visibility('mercado-pago');raise exception 'Control Center MFA bypass';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_mp_production_oauth_authorize('fe720000-0000-0000-0000-000000000002');raise exception 'another store allowed';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"fe710000-0000-0000-0000-000000000001"}',true);
do $test$ begin
 assert public.pitacco_mp_production_oauth_status('fe720000-0000-0000-0000-000000000001')->>'payments_enabled'='false';
 begin perform public.pitacco_mp_production_oauth_authorize('fe720000-0000-0000-0000-000000000002');raise exception 'other store bypass';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role authenticated;
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"fe710000-0000-0000-0000-000000000099"}',true);
do $test$ begin
 begin perform public.pitacco_mp_production_oauth_authorize('fe720000-0000-0000-0000-000000000001');raise exception 'invalid session allowed';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"fe710000-0000-0000-0000-000000000001"}',true);
reset role;
set local role service_role;
do $test$ declare s uuid:='fe720000-0000-0000-0000-000000000001';a uuid:='fe710000-0000-0000-0000-000000000001';j jsonb;begin
 assert public.pitacco_mp_production_oauth_envelope(s,a,a)->>'revision'='1';
 j:=public.pitacco_mp_production_oauth_start(s,a,a,1,repeat('a',43),'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
 perform public.pitacco_mp_production_oauth_consume(s,a,a,repeat('a',43));
 assert public.pitacco_mp_production_oauth_stage((j->>'claim')::uuid,s,a,a,'456','me***@example.invalid',now()+interval '1 day','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'pending_confirmation'='true';
 perform set_config('test.mp_pending_claim',j->>'claim',true);
end $test$;
reset role;
do $test$ begin
 assert not exists(select 1 from pitacco_private.mp_production_oauth_connection);
 assert (select expected_merchant_user_id is null from pitacco_private.mp_production_pilot);
 assert not has_function_privilege('service_role','public.pitacco_mp_production_oauth_commit(uuid,uuid,uuid,uuid,text,timestamptz,text,text,text)','execute');
end $test$;
set local role authenticated;
do $test$ declare s uuid:='fe720000-0000-0000-0000-000000000001';c uuid:=current_setting('test.mp_pending_claim')::uuid;begin
 assert public.pitacco_mp_production_oauth_pending_status(s)->>'merchant_user_id'='456';
 begin perform public.pitacco_mp_production_oauth_confirm(s,c,'999',true);raise exception 'wrong merchant confirmation';exception when insufficient_privilege then null;end;
 assert public.pitacco_mp_production_oauth_confirm(s,c,'456',true)->>'connected'='true';
 assert public.pitacco_mp_production_oauth_pending_status(s) is null;
 assert public.pitacco_mp_pilot_pix_status(s)->>'ready'='false';
 begin perform public.pitacco_mp_pilot_pix_authorize(s,'456',100,true,repeat('a',64));raise exception 'Pix enabled unexpectedly';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_mp_production_oauth_confirm(s,c,'456',true);raise exception 'confirmation replay';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='sandbox');
 assert not exists(select 1 from pitacco_private.integration_provider_release where provider='mercado-pago' and platform_enabled);
 assert not has_table_privilege('authenticated','pitacco_private.mp_production_pilot','insert');
end $test$;
rollback;
