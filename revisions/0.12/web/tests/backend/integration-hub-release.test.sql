begin;
insert into auth.users(id,email,email_confirmed_at) values ('f4100000-0000-0000-0000-000000000001','hub-owner@example.invalid',now()),('f4100000-0000-0000-0000-000000000002','hub-manager@example.invalid',now());
insert into public.stores(id,name) values ('f4200000-0000-0000-0000-000000000001','Hub fixture'),('f4200000-0000-0000-0000-000000000002','Hub other');
insert into public.store_members(store_id,user_id,role) values ('f4200000-0000-0000-0000-000000000001','f4100000-0000-0000-0000-000000000002','gestor');
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('f4100000-0000-0000-0000-000000000001',sha256(convert_to('hub-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
set local role authenticated;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000002',true);
do $test$ begin
 assert public.pitacco_merchant_integration_catalog('f4200000-0000-0000-0000-000000000001')='[]'::jsonb;
 begin perform public.pitacco_merchant_integration_catalog('f4200000-0000-0000-0000-000000000002');raise exception 'cross store bypass';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_owner_integration_catalog();raise exception 'owner read bypass';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_owner_integration_release('99entrega',true,1);raise exception 'owner release bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
do $test$ begin
 assert jsonb_array_length(public.pitacco_owner_integration_catalog())=10;
 begin perform public.pitacco_owner_integration_release('99entrega',true,1);raise exception 'unapproved connector bypass';exception when invalid_parameter_value then null;end;
end $test$;
reset role;
-- Simulated verified deployment only; never set these flags for unimplemented adapters.
update pitacco_private.integration_provider_release set connector_ready=true,production_approved=true where provider='99entrega';
set local role authenticated;
select set_config('request.jwt.claims','{"aal":"aal1"}',true);
do $test$ begin
 begin perform public.pitacco_owner_integration_release('99entrega',true,1);raise exception 'MFA bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
select public.pitacco_owner_integration_release('99entrega',true,1);
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000002',true);
do $test$ declare j jsonb;begin
 j:=public.pitacco_merchant_integration_catalog('f4200000-0000-0000-0000-000000000001');
 assert jsonb_array_length(j)=1 and j->0->>'provider'='99entrega';
 assert j->0->>'connected'='false' and j->0->>'store_enabled'='false';
end $test$;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000001',true);
do $test$ begin
 begin perform public.pitacco_owner_integration_release('99entrega',false,1);raise exception 'stale revision bypass';exception when serialization_failure then null;end;
 perform public.pitacco_owner_integration_release('99entrega',false,2);
end $test$;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000002',true);
do $test$ begin assert public.pitacco_merchant_integration_catalog('f4200000-0000-0000-0000-000000000001')='[]'::jsonb;end $test$;
reset role;
do $test$ begin
 assert (select count(*) from pitacco_private.integration_release_audit where provider='99entrega')=2;
 assert not has_table_privilege('authenticated','pitacco_private.integration_provider_release','update');
 assert not has_function_privilege('anon','public.pitacco_merchant_integration_catalog(uuid)','execute');
end $test$;
rollback;
