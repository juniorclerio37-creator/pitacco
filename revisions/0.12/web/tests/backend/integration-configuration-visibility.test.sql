begin;
insert into auth.users(id,email,email_confirmed_at) values('ad710000-0000-0000-0000-000000000001','visibility-owner@example.invalid',now()),('ad710000-0000-0000-0000-000000000002','visibility-manager@example.invalid',now());
insert into auth.sessions(id,user_id) values('ad710000-0000-0000-0000-000000000001','ad710000-0000-0000-0000-000000000001'),('ad710000-0000-0000-0000-000000000002','ad710000-0000-0000-0000-000000000002') on conflict do nothing;
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('ad710000-0000-0000-0000-000000000001',sha256(convert_to('visibility-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
insert into public.stores(id,name) values('ad720000-0000-0000-0000-000000000001','Visibility test'),('ad720000-0000-0000-0000-000000000002','Other store');
insert into public.store_members(store_id,user_id,role) values('ad720000-0000-0000-0000-000000000001','ad710000-0000-0000-0000-000000000002','gestor');
set local role authenticated;
select set_config('request.jwt.claim.sub','ad710000-0000-0000-0000-000000000002',true);
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"ad710000-0000-0000-0000-000000000002"}',true);
do $test$ begin
 assert public.pitacco_merchant_integration_visibility('ad720000-0000-0000-0000-000000000001')='[]'::jsonb;
 begin perform public.pitacco_owner_set_integration_visibility('mercado-pago',true,1);raise exception 'manager bypass';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_merchant_integration_visibility('ad720000-0000-0000-0000-000000000002');raise exception 'cross-store bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','ad710000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"ad710000-0000-0000-0000-000000000001"}',true);
do $test$ begin
 begin perform public.pitacco_owner_set_integration_visibility('mercado-pago',true,1);raise exception 'MFA bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"ad710000-0000-0000-0000-000000000001"}',true);
do $test$ begin
 assert public.pitacco_owner_integration_visibility('mercado-pago')->>'visible'='false';
 assert public.pitacco_owner_set_integration_visibility('mercado-pago',true,1)->>'visible'='true';
 begin perform public.pitacco_owner_set_integration_visibility('mercado-pago',false,1);raise exception 'stale revision';exception when serialization_failure then null;end;
end $test$;
select set_config('request.jwt.claim.sub','ad710000-0000-0000-0000-000000000002',true);
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"ad710000-0000-0000-0000-000000000002"}',true);
do $test$ begin
 assert public.pitacco_merchant_integration_visibility('ad720000-0000-0000-0000-000000000001')='["mercado-pago"]'::jsonb;
 assert not exists(select 1 from jsonb_array_elements(public.pitacco_merchant_integration_catalog('ad720000-0000-0000-0000-000000000001')) e where e->>'provider'='mercado-pago');
end $test$;
reset role;
do $test$ begin
 assert not exists(select 1 from pitacco_private.integration_provider_release where provider='mercado-pago' and (connector_ready or production_approved or platform_enabled));
 assert not has_table_privilege('authenticated','pitacco_private.integration_configuration_visibility','update');
 assert not has_function_privilege('anon','public.pitacco_owner_set_integration_visibility(text,boolean,bigint)','execute');
end $test$;
set local role authenticated;
select set_config('request.jwt.claim.sub','ad710000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"ad710000-0000-0000-0000-000000000001"}',true);
select public.pitacco_owner_set_integration_visibility('mercado-pago',false,2);
reset role;
do $test$ begin assert (select count(*) from pitacco_private.integration_configuration_visibility_audit where provider='mercado-pago')=2;end $test$;
rollback;
