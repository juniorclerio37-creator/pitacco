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
insert into pitacco_private.mp_production_pilot(store_id,expected_merchant_user_id,enabled) values('fe720000-0000-0000-0000-000000000001','456',true);
insert into pitacco_private.integration_credential_vault(provider,environment,revision,key_id,iv,ciphertext) values('mercado-pago','production',1,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
set local role authenticated;
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"fe710000-0000-0000-0000-000000000001"}',true);
do $test$ begin
 assert public.pitacco_mp_production_oauth_authorize('fe720000-0000-0000-0000-000000000001')->>'actor'='fe710000-0000-0000-0000-000000000001';
 begin perform public.pitacco_owner_integration_visibility('mercado-pago');raise exception 'Control Center MFA bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"fe710000-0000-0000-0000-000000000001"}',true);
do $test$ begin
 assert public.pitacco_mp_production_oauth_status('fe720000-0000-0000-0000-000000000001')->>'payments_enabled'='false';
 begin perform public.pitacco_mp_production_oauth_authorize('fe720000-0000-0000-0000-000000000002');raise exception 'other store bypass';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='fe720000-0000-0000-0000-000000000001';a uuid:='fe710000-0000-0000-0000-000000000001';j jsonb;begin
 assert public.pitacco_mp_production_oauth_envelope(s,a,a)->>'revision'='1';
 j:=public.pitacco_mp_production_oauth_start(s,a,a,1,repeat('a',43),'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
 perform public.pitacco_mp_production_oauth_consume(s,a,a,repeat('a',43));
 assert public.pitacco_mp_production_oauth_stage((j->>'claim')::uuid,s,a,a,'456','me***@example.invalid',now()+interval '1 day','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'pending_confirmation'='true';
 perform set_config('test.mp_pix_claim',j->>'claim',true);
end $test$;
reset role;
set local role authenticated;
do $test$ declare s uuid:='fe720000-0000-0000-0000-000000000001'; c uuid:=current_setting('test.mp_pix_claim')::uuid;begin
 assert public.pitacco_mp_production_oauth_confirm(s,c,'456',true)->>'connected'='true';
end $test$;
reset role;
do $test$ begin
 assert not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='sandbox');
 assert not exists(select 1 from pitacco_private.integration_provider_release where provider='mercado-pago' and platform_enabled);
 assert not has_table_privilege('authenticated','pitacco_private.mp_production_pilot','insert');
end $test$;
set local role authenticated;
do $test$ declare s uuid:='fe720000-0000-0000-0000-000000000001';begin
 begin perform public.pitacco_mp_pilot_pix_authorize(s,'456',100,true,repeat('a',64));raise exception 'disabled pilot allowed';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update pitacco_private.mp_production_pilot set pix_enabled=true;
set local role authenticated;
do $test$ declare s uuid:='fe720000-0000-0000-0000-000000000001';j jsonb;begin
 begin perform public.pitacco_mp_pilot_pix_authorize(s,'456',100,false,repeat('a',64));raise exception 'missing consent';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_mp_pilot_pix_authorize(s,'999',100,true,repeat('a',64));raise exception 'wrong seller';exception when insufficient_privilege then null;end;
 j:=public.pitacco_mp_pilot_pix_authorize(s,'456',100,true,repeat('a',64));
 perform set_config('test.mp_pix_attempt',j->>'attempt_id',true);
 begin perform public.pitacco_mp_pilot_pix_authorize(s,'456',100,true,repeat('a',64));raise exception 'duplicate attempt';exception when unique_violation then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='fe720000-0000-0000-0000-000000000001';u uuid:='fe710000-0000-0000-0000-000000000001';a uuid:=current_setting('test.mp_pix_attempt')::uuid; j jsonb;begin
 begin perform public.pitacco_mp_pilot_pix_claim(s,u,u,a,repeat('b',64));raise exception 'payer mismatch';exception when insufficient_privilege then null;end;
 j:=public.pitacco_mp_pilot_pix_claim(s,u,u,a,repeat('a',64));
 assert j->'attempt'->>'dispatch_state'='claimed';
 begin perform public.pitacco_mp_pilot_pix_claim(s,u,u,a,repeat('a',64));raise exception 'replay';exception when insufficient_privilege then null;end;
 assert public.pitacco_mp_pilot_pix_record(s,u,u,a,null,null,100,'456')->>'dispatch_state'='unknown';
 begin perform public.pitacco_mp_pilot_pix_claim(s,u,u,a,repeat('a',64));raise exception 'unknown retried';exception when insufficient_privilege then null;end;
 assert public.pitacco_mp_pilot_pix_read_scope(s,u,u,a)->'attempt'->>'dispatch_state'='unknown';
end $test$;
reset role;
update pitacco_private.mp_production_pix_attempt set claimed_at=now()-interval '1 minute';
set local role authenticated;
do $test$ begin
 assert public.pitacco_mp_pilot_pix_retry_status('fe720000-0000-0000-0000-000000000001');
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='fe720000-0000-0000-0000-000000000001';u uuid:='fe710000-0000-0000-0000-000000000001';a uuid:=current_setting('test.mp_pix_attempt')::uuid; j jsonb;begin
 begin perform public.pitacco_mp_pilot_pix_retry_claim(s,u,u,a,repeat('b',64));raise exception 'changed payer accepted';exception when insufficient_privilege then null;end;
 j:=public.pitacco_mp_pilot_pix_retry_claim(s,u,u,a,repeat('a',64));
 assert j->'attempt'->>'id'=a::text;
 assert j->'attempt'->>'dispatch_state'='claimed';
 assert public.pitacco_mp_pilot_pix_record(s,u,u,a,null,null,100,'456')->>'dispatch_state'='unknown';
 begin perform public.pitacco_mp_pilot_pix_retry_claim(s,u,u,a,repeat('a',64));raise exception 'second replay accepted';exception when insufficient_privilege then null;end;

 assert public.pitacco_mp_pilot_pix_record(s,u,u,a,'987','pending',100,'456')->>'payment_status'='pending';
 assert public.pitacco_mp_pilot_webhook_scope('987') is null;
 assert public.pitacco_mp_pilot_webhook_scope('999') is null;
 assert public.pitacco_mp_webhook_production_record(1,'987','fixture-signed-pix','1796472000')->>'recorded'='true';
 j:=public.pitacco_mp_pilot_webhook_scope('987');
 assert j->'attempt'->>'id'=a::text;
 begin perform public.pitacco_mp_pilot_webhook_apply((j->>'receipt_id')::uuid,a,'987',s,'999',100,'approved',now());raise exception 'wrong merchant';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_mp_pilot_webhook_apply((j->>'receipt_id')::uuid,a,'987',s,'456',200,'approved',now());raise exception 'wrong amount';exception when insufficient_privilege then null;end;
 assert public.pitacco_mp_pilot_webhook_apply((j->>'receipt_id')::uuid,a,'987',s,'456',100,'approved',now())->>'payment_status'='approved';
 assert public.pitacco_mp_pilot_webhook_apply((j->>'receipt_id')::uuid,a,'987',s,'456',100,'approved',now())->>'duplicate'='true';
 assert public.pitacco_mp_pilot_webhook_scope('987') is null;
 begin perform public.pitacco_mp_pilot_pix_record(s,u,u,a,'988','approved',100,'456');raise exception 'id replaced';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_mp_pilot_pix_record(s,u,u,a,'987','pending',100,'456');raise exception 'status regressed';exception when invalid_parameter_value then null;end;
end $test$;
reset role;
insert into pitacco_private.mercado_pago_production_webhook_inbox(revision,payment_id,request_id,signed_timestamp,received_at) values(1,'987','fixture-stale','1796472001',now()+interval '1 second');
set local role service_role;
do $test$ declare j jsonb; a uuid:=current_setting('test.mp_pix_attempt')::uuid;begin
 j:=public.pitacco_mp_pilot_webhook_scope('987');
 assert public.pitacco_mp_pilot_webhook_apply((j->>'receipt_id')::uuid,a,'987','fe720000-0000-0000-0000-000000000001','456',100,'pending',now()-interval '1 second')->>'stale'='true';
 assert public.pitacco_mp_pilot_webhook_scope('987') is null;
end $test$;
reset role;
set local role authenticated;
do $test$ begin
 assert public.pitacco_mp_pilot_pix_status('fe720000-0000-0000-0000-000000000001')->>'payment_status'='approved';
 assert public.pitacco_mp_pilot_pix_status('fe720000-0000-0000-0000-000000000001')->>'webhook_verified_status'='approved';
 begin perform public.pitacco_mp_pilot_webhook_scope('987');raise exception 'merchant read service scope';exception when insufficient_privilege then null;end;
end $test$;
reset role;
rollback;
