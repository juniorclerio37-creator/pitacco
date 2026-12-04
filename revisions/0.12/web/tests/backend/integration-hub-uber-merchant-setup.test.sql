begin;
insert into auth.users(id,email,email_confirmed_at) values('af100000-0000-0000-0000-000000000001','uber-fixture@example.invalid',now());
insert into auth.sessions(id,user_id) values('af100000-0000-0000-0000-000000000001','af100000-0000-0000-0000-000000000001') on conflict do nothing;
insert into public.stores(id,name) values('af200000-0000-0000-0000-000000000001','Uber A'),('af200000-0000-0000-0000-000000000002','Uber B');
insert into public.store_members(store_id,user_id,role) values('af200000-0000-0000-0000-000000000001','af100000-0000-0000-0000-000000000001','gestor');
update pitacco_private.integration_provider_release set connector_ready=true,production_approved=true,platform_enabled=true where provider='uber-direct';
set local role authenticated;
select set_config('request.jwt.claim.sub','af100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"session_id":"af100000-0000-0000-0000-000000000001","role":"authenticated"}',true);
do $test$ declare s uuid:='af200000-0000-0000-0000-000000000001';j jsonb;begin
 assert public.pitacco_uber_merchant_status(s,'sandbox')->>'configured'='false';
 begin perform public.pitacco_uber_merchant_claim('af200000-0000-0000-0000-000000000002','sandbox');raise exception 'cross-store claim';exception when insufficient_privilege then null;end;
 j:=public.pitacco_uber_merchant_claim(s,'sandbox');
 perform set_config('pitacco.test_uber_claim',j->>'claim',true);
 assert j->>'revision'='1';
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='af200000-0000-0000-0000-000000000001';c uuid:=current_setting('pitacco.test_uber_claim')::uuid;customer uuid:='af300000-0000-0000-0000-000000000001';f text:=repeat('a',64);j jsonb;e bigint:=floor(extract(epoch from clock_timestamp()+interval '29 days')*1000)::bigint;begin
 begin perform public.pitacco_uber_merchant_begin(c,s,'production',customer,f);raise exception 'wrong environment';exception when insufficient_privilege then null;end;
 j:=public.pitacco_uber_merchant_begin(c,s,'sandbox',customer,f);
 assert j->>'authorized'='true';
 begin perform public.pitacco_uber_merchant_begin(c,s,'sandbox',customer,f);raise exception 'replay';exception when insufficient_privilege then null;end;
 j:=public.pitacco_uber_merchant_commit(c,s,'sandbox',customer,f,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA',e);
 assert j->>'configured'='true' and j->>'account_verified'='true' and j->>'dispatch_enabled'='false' and j->>'environment_verified'='false';
 j:=public.pitacco_uber_token_claim(s,'sandbox',1,f);
 assert j->>'state'='cached' and j->>'token_id'=c::text and (j->>'expires_at')::bigint=e;
end $test$;
reset role;
set local role authenticated;
do $test$ declare s uuid:='af200000-0000-0000-0000-000000000001';j jsonb;begin
 j:=public.pitacco_uber_merchant_status(s,'sandbox');
 assert j->>'configured'='true' and j->>'setup_available'='false' and j->>'dispatch_enabled'='false';
 assert not (j ? 'envelope');
 assert public.pitacco_merchant_integration_capabilities(s)='[]'::jsonb;
end $test$;
reset role;
do $test$ begin
 assert not has_function_privilege('authenticated','public.pitacco_uber_merchant_begin(uuid,uuid,text,uuid,text)','execute');
 assert not has_table_privilege('authenticated','pitacco_private.integration_uber_merchant_setup','select');
end $test$;
rollback;
