begin;
insert into auth.users(id,email,email_confirmed_at) values ('f5100000-0000-0000-0000-000000000001','cap-manager@example.invalid',now());
insert into public.stores(id,name) values ('f5200000-0000-0000-0000-000000000001','Capability fixture'),('f5200000-0000-0000-0000-000000000002','Capability other');
insert into public.store_members(store_id,user_id,role) values ('f5200000-0000-0000-0000-000000000001','f5100000-0000-0000-0000-000000000001','gestor');
-- Attestation and provider approval are simulated in isolated SQL tests only.
update pitacco_private.integration_provider_release set connector_ready=true,production_approved=true,platform_enabled=true where provider in ('pagbank','mercado-pago','99entrega');
insert into pitacco_private.integration_store_connection(store_id,provider,store_eligible,connected,credentials_verified,store_enabled,capabilities) values
 ('f5200000-0000-0000-0000-000000000001','pagbank',true,true,true,true,array['payment.pix_online','delivery.dispatch','payment.pix_online']),
 ('f5200000-0000-0000-0000-000000000001','mercado-pago',true,true,true,false,array['payment.card_online']),
 ('f5200000-0000-0000-0000-000000000001','99entrega',true,true,true,true,array['delivery.quote','delivery.dispatch']),
 ('f5200000-0000-0000-0000-000000000002','mercado-pago',true,true,true,true,array['payment.card_online']);
set local role authenticated;
select set_config('request.jwt.claim.sub','f5100000-0000-0000-0000-000000000001',true);
do $test$ declare j jsonb;begin
 j:=public.pitacco_merchant_integration_capabilities('f5200000-0000-0000-0000-000000000001');
 assert jsonb_array_length(j)=3;
 assert j @> '[{"provider":"pagbank","capability":"payment.pix_online"},{"provider":"99entrega","capability":"delivery.dispatch"},{"provider":"99entrega","capability":"delivery.quote"}]'::jsonb;
 begin perform public.pitacco_merchant_integration_capabilities('f5200000-0000-0000-0000-000000000002');raise exception 'cross tenant access';exception when insufficient_privilege then null;end;
 begin perform 1 from pitacco_private.integration_store_connection;raise exception 'private table readable';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $acl$ begin
 assert not has_table_privilege('authenticated','pitacco_private.integration_store_connection','update');
 assert not has_function_privilege('anon','public.pitacco_merchant_integration_capabilities(uuid)','execute');
end $acl$;
update pitacco_private.integration_provider_release set platform_enabled=false where provider='99entrega';
update pitacco_private.integration_store_connection set store_enabled=false where provider='pagbank' and store_id='f5200000-0000-0000-0000-000000000001';
set local role authenticated;
do $test$ declare j jsonb;begin
 assert public.pitacco_merchant_integration_capabilities('f5200000-0000-0000-0000-000000000001')='[]'::jsonb;
 j:=public.pitacco_merchant_integration_catalog('f5200000-0000-0000-0000-000000000001');
 assert j @> '[{"provider":"99entrega","connected":true,"platform_enabled":false}]'::jsonb;
end $test$;
reset role;
rollback;
