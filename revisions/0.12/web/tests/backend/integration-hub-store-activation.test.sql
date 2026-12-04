begin;
insert into auth.users(id,email,email_confirmed_at) values ('fb100000-0000-0000-0000-000000000001','activation-manager@example.invalid',now());
insert into public.stores(id,name) values ('fb200000-0000-0000-0000-000000000001','Activation A'),('fb200000-0000-0000-0000-000000000002','Activation B');
insert into public.store_members(store_id,user_id,role) values ('fb200000-0000-0000-0000-000000000001','fb100000-0000-0000-0000-000000000001','gestor');
update pitacco_private.integration_provider_release set connector_ready=true,production_approved=true,platform_enabled=true where provider='99entrega';
insert into pitacco_private.integration_store_connection(store_id,provider,store_eligible,connected,credentials_verified,store_enabled,capabilities) values
 ('fb200000-0000-0000-0000-000000000001','99entrega',true,true,true,false,array['delivery.quote','delivery.dispatch']),
 ('fb200000-0000-0000-0000-000000000002','99entrega',true,true,true,false,array['delivery.quote']);
set local role authenticated;
select set_config('request.jwt.claim.sub','fb100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='fb200000-0000-0000-0000-000000000001';j jsonb;begin
 assert public.pitacco_merchant_integration_capabilities(s)='[]'::jsonb;
 j:=public.pitacco_merchant_integration_activate(s,'99entrega',true,1);
 assert j->>'store_enabled'='true' and j->>'revision'='2';
 assert jsonb_array_length(public.pitacco_merchant_integration_capabilities(s))=2;
 begin perform public.pitacco_merchant_integration_activate(s,'99entrega',false,1);raise exception 'stale revision accepted';exception when serialization_failure then null;end;
 begin perform public.pitacco_merchant_integration_activate('fb200000-0000-0000-0000-000000000002','99entrega',true,1);raise exception 'cross store activation';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update pitacco_private.integration_provider_release set platform_enabled=false where provider='99entrega';
set local role authenticated;
do $test$ declare s uuid:='fb200000-0000-0000-0000-000000000001';begin
 assert public.pitacco_merchant_integration_capabilities(s)='[]'::jsonb;
 perform public.pitacco_merchant_integration_activate(s,'99entrega',false,2);
 begin perform public.pitacco_merchant_integration_activate(s,'99entrega',true,3);raise exception 'global pause bypass';exception when invalid_parameter_value then null;end;
end $test$;
reset role;
rollback;
