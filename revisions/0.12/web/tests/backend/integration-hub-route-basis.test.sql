begin;
-- Synthetic orders only; grants below exist solely in this rollback rehearsal.
insert into auth.users(id,email,email_confirmed_at) values ('ab100000-0000-0000-0000-000000000001','hub-manager@example.invalid',now());
insert into auth.sessions(id,user_id) values('ab100000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000001') on conflict do nothing;
insert into public.stores(id,name) values ('ab200000-0000-0000-0000-000000000001','Hub A'),('ab200000-0000-0000-0000-000000000002','Hub B');
insert into public.store_members(store_id,user_id,role) values ('ab200000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000001','gestor');
-- Use the real commercial plan flow for both synthetic stores. Do not disable
-- the mandatory plan gate or modify the production billing rules.
insert into public.store_members(store_id,user_id,role) values ('ab200000-0000-0000-0000-000000000002','ab100000-0000-0000-0000-000000000001','gestor');
select set_config('request.jwt.claim.sub','ab100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"sub":"ab100000-0000-0000-0000-000000000001","role":"authenticated","session_id":"ab100000-0000-0000-0000-000000000001"}',true);
select public.pitacco_merchant_confirm_plan_change('ab200000-0000-0000-0000-000000000001','free','2026-11-24-v4');
select public.pitacco_merchant_confirm_plan_change('ab200000-0000-0000-0000-000000000002','free','2026-11-24-v4');
delete from public.store_members where store_id='ab200000-0000-0000-0000-000000000002' and user_id='ab100000-0000-0000-0000-000000000001';
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values
 ('ab300000-0000-0000-0000-000000000001','ab200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','ready','{}'),
 ('ab300000-0000-0000-0000-000000000002','ab200000-0000-0000-0000-000000000002','Delivery próprio',20,'proprio','accepted','ready','{}'),
 ('ab300000-0000-0000-0000-000000000003','ab200000-0000-0000-0000-000000000001','iFood',20,'ifood','accepted','ready','{}');
update pitacco_private.integration_provider_release set connector_ready=true,production_approved=true,platform_enabled=true where provider in ('lalamove','uber-direct');
insert into pitacco_private.integration_store_connection(store_id,provider,store_eligible,connected,credentials_verified,store_enabled,capabilities)
 select 'ab200000-0000-0000-0000-000000000001',p,true,true,true,true,array['delivery.quote','delivery.dispatch'] from unnest(array['lalamove','uber-direct']) p;
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext)
 select p,'production','ab200000-0000-0000-0000-000000000001',1,'fixture','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA' from unnest(array['lalamove','uber-direct']) p;


update public.stores set address='Rua Sintética',address_number='1',neighborhood='Bairro Teste',city='Nova Iguaçu',state='RJ',postal_code='26000000' where id='ab200000-0000-0000-0000-000000000001';
update public.stores set latitude=-22.7,longitude=-43.4 where id='ab200000-0000-0000-0000-000000000001';
insert into public.pitacco_delivery_route_quotes(id,store_id,request_id,destination_address,distance_m,fee,pricing_updated_at,created_at,expires_at,destination_latitude,destination_longitude)
values('ab800000-0000-0000-0000-000000000001','ab200000-0000-0000-0000-000000000001','ab900000-0000-0000-0000-000000000001','Rua Sintética, 22, Bairro Teste, Nova Iguaçu, RJ, CEP 26000000',1500,5,now(),now()-interval '1 minute',now()+interval '5 minutes',-22.71,-43.41);
update public.orders set request_id='ab900000-0000-0000-0000-000000000001',receipt='{"address":"Rua Sintética, 22, Bairro Teste, Nova Iguaçu, RJ, CEP 26000000","logistics":"loja","delivery_location":{"latitude":-22.71,"longitude":-43.41}}' where id='ab300000-0000-0000-0000-000000000001';
insert into pitacco_private.integration_lalamove_merchant_setup(store_id,environment,account_fingerprint,credential_revision,city_count) values('ab200000-0000-0000-0000-000000000001','production',repeat('a',64),1,1);
do $test$ begin
 assert not has_function_privilege('authenticated','public.pitacco_delivery_hub_route_basis(uuid,uuid,uuid,uuid)','execute');
end $test$;
set local role service_role;
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';a uuid:='ab100000-0000-0000-0000-000000000001';j jsonb;begin
 j:=public.pitacco_delivery_hub_route_basis(s,o,a,a);
 assert j->>'storeId'=s::text and j->>'orderId'=o::text;
 assert (j#>>'{origin,lat}')::numeric=-22.7 and (j#>>'{destination,lat}')::numeric=-22.71;
 assert not (j?'routeMeters') and not (j?'distance_m');
 assert public.pitacco_delivery_hub_lalamove_quote_context(s,o,a,a) is null;
 perform set_config('pitacco.route_basis_fixture',j->>'basisFingerprint',true);
 perform set_config('pitacco.order_fingerprint_fixture',j->>'orderFingerprint',true);

 assert public.pitacco_delivery_hub_route_basis(s,'ab300000-0000-0000-0000-000000000002',a,a) is null;
 begin perform public.pitacco_delivery_hub_route_basis(s,o,a,gen_random_uuid());raise exception 'invalid session accepted';exception when insufficient_privilege then null;end;
end $test$;
reset role;
insert into pitacco_private.integration_lalamove_quote_service(store_id,environment,credential_revision,account_fingerprint,store_city,store_state,city_code,service_type,vehicle,enabled) values
 ('ab200000-0000-0000-0000-000000000001','production',1,repeat('a',64),'Nova Iguaçu','RJ','BR RIO','MOTORCYCLE','moto',true),
 ('ab200000-0000-0000-0000-000000000001','production',1,repeat('a',64),'Nova Iguaçu','RJ','BR RIO','BIKE_FIXTURE','bike',false);
do $test$ begin
 assert not has_function_privilege('authenticated','public.pitacco_delivery_hub_lalamove_quote_context(uuid,uuid,uuid,uuid)','execute');
 assert not has_table_privilege('service_role','pitacco_private.integration_lalamove_quote_service','insert');
end $test$;
set local role service_role;
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';a uuid:='ab100000-0000-0000-0000-000000000001';j jsonb;begin
 j:=public.pitacco_delivery_hub_lalamove_quote_context(s,o,a,a);
 assert j->>'cityCode'='BR RIO' and j->>'accountReference'=repeat('a',64) and jsonb_array_length(j->'serviceMappings')=1 and j->'serviceMappings'->0->>'vehicle'='moto';
 assert j->'basis'->>'basisFingerprint'=current_setting('pitacco.route_basis_fixture') and j->'envelope'?'ciphertext';
 assert public.pitacco_delivery_hub_lalamove_quote_context(s,'ab300000-0000-0000-0000-000000000002',a,a) is null;
end $test$;
reset role;
set local role authenticated;
do $test$ declare j jsonb;begin
 j:=public.pitacco_merchant_delivery_quote_authorize('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001');
 assert j->>'available'='true' and j->>'actorId'='ab100000-0000-0000-0000-000000000001' and j->>'sessionId'='ab100000-0000-0000-0000-000000000001';
 assert not (j?'envelope') and not (j?'basis');
 assert public.pitacco_merchant_delivery_quote_authorize('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000002')->>'available'='false';
 begin perform public.pitacco_merchant_delivery_quote_authorize('ab200000-0000-0000-0000-000000000002','ab300000-0000-0000-0000-000000000002');raise exception 'unauthorized';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';a uuid:='ab100000-0000-0000-0000-000000000001';q jsonb;j jsonb;ts bigint:=floor(extract(epoch from clock_timestamp())*1000);begin
 q:=jsonb_build_object('storeId',s,'orderId',o,'provider','lalamove','environment','production','accountReference',repeat('a',64),'credentialRevision',1,'connectionRevision',1,'releaseRevision',1,'routeRevision',1,'estimateId','partner_fixture','externalOrderId','fixture_order','vehicle','bike','vehicleVerified',true,'currency','BRL','feeCents',900,'distanceMeters',3000,'createdAt',ts,'expiresAt',ts+240000);
 begin perform public.pitacco_delivery_hub_partner_quote_record(s,o,'production',a,a,current_setting('pitacco.order_fingerprint_fixture'),repeat('c',64),1,jsonb_build_array(q));raise exception 'wrong basis accepted';exception when serialization_failure then null;end;
 begin perform public.pitacco_delivery_hub_partner_quote_record(s,o,'production',a,a,current_setting('pitacco.order_fingerprint_fixture'),current_setting('pitacco.route_basis_fixture'),1,jsonb_build_array(q||'{"distanceMeters":3001}'::jsonb));raise exception 'out of policy';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_delivery_hub_partner_quote_record(s,o,'production',a,a,current_setting('pitacco.order_fingerprint_fixture'),current_setting('pitacco.route_basis_fixture'),1,jsonb_build_array(q));
 assert jsonb_array_length(j)=1;
 perform set_config('pitacco.partner_quote_fixture',j->0->>'quoteId',true);
end $test$;
reset role;
do $test$ begin
 assert (select route_meters=3000 and provider_distance_meters=3000 and route_basis_fingerprint=current_setting('pitacco.route_basis_fixture') from pitacco_private.integration_hub_quote where id=current_setting('pitacco.partner_quote_fixture')::uuid);
 assert not has_function_privilege('authenticated','public.pitacco_delivery_hub_partner_quote_record(uuid,uuid,text,uuid,uuid,text,text,bigint,jsonb)','execute');
end $test$;
set local role authenticated;
do $test$ begin
 assert jsonb_array_length(public.pitacco_merchant_delivery_quote_preview('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001')->'quotes')=1;
end $test$;
reset role;
insert into auth.users(id,email,email_confirmed_at) values
 ('ad100000-0000-0000-0000-000000000001','own-priority-fixture@example.invalid',now()),
 ('ad100000-0000-0000-0000-000000000002','other-store-fixture@example.invalid',now());
insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values
 ('ad200000-0000-0000-0000-000000000001','ad100000-0000-0000-0000-000000000001','Equipe própria','propria','ab200000-0000-0000-0000-000000000001',true,true),
 ('ad200000-0000-0000-0000-000000000002','ad100000-0000-0000-0000-000000000002','Outra loja','propria','ab200000-0000-0000-0000-000000000002',true,true);
set local role authenticated;
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';j jsonb;begin
 j:=public.pitacco_merchant_delivery_quote_preview(s,o);
 assert j->>'ownPriority'='true' and jsonb_array_length(j->'quotes')=1;
 assert public.pitacco_merchant_delivery_quote_authorize(s,o)->>'available'='true';
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';a uuid:='ab100000-0000-0000-0000-000000000001';begin
 assert public.pitacco_delivery_hub_route_basis(s,o,a,a)->>'basisFingerprint'=current_setting('pitacco.route_basis_fixture');
end $test$;
reset role;
update public.couriers set available=false where id='ad200000-0000-0000-0000-000000000001';
set local role authenticated;
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';begin
 assert public.pitacco_merchant_delivery_quote_authorize(s,o)->>'available'='true';
 assert jsonb_array_length(public.pitacco_merchant_delivery_quote_preview(s,o)->'quotes')=1;
 assert public.pitacco_merchant_delivery_quote_preview(s,o)->>'ownPriority'='false';
end $test$;
reset role;
update public.stores set latitude=-22.72 where id='ab200000-0000-0000-0000-000000000001';
set local role service_role;
do $test$ begin
 assert public.pitacco_delivery_hub_route_basis('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000001')->>'basisFingerprint' is distinct from current_setting('pitacco.route_basis_fixture');
end $test$;
reset role;
set local role authenticated;
do $test$ begin
 assert jsonb_array_length(public.pitacco_merchant_delivery_quote_preview('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001')->'quotes')=0;
end $test$;
reset role;
update public.orders set receipt=jsonb_set(receipt,'{delivery_location,latitude}','-22.73') where id='ab300000-0000-0000-0000-000000000001';
set local role service_role;
do $test$ begin
 assert public.pitacco_delivery_hub_route_basis('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000001') is null;
end $test$;
reset role;
rollback;

-- Isolated rehearsal of the trusted synthetic quote persistence. No API call.
begin;
insert into auth.users(id,email,email_confirmed_at) values('ac100000-0000-0000-0000-000000000001','lala-synthetic@example.invalid',now());
insert into auth.sessions(id,user_id) values('ac100000-0000-0000-0000-000000000001','ac100000-0000-0000-0000-000000000001') on conflict do nothing;
insert into public.stores(id,name) values('ac200000-0000-0000-0000-000000000001','Lalamove synthetic fixture');
insert into public.store_members(store_id,user_id,role) values('ac200000-0000-0000-0000-000000000001','ac100000-0000-0000-0000-000000000001','gestor');
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('ac100000-0000-0000-0000-000000000001',sha256(convert_to('lala-synthetic','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
select set_config('request.jwt.claim.sub','ac100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"ac100000-0000-0000-0000-000000000001"}',true);
select public.pitacco_merchant_confirm_plan_change('ac200000-0000-0000-0000-000000000001','free','2026-11-24-v4');
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values('ac300000-0000-0000-0000-000000000001','ac200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','ready','{"pitacco_sandbox_fixture":true}');
insert into pitacco_private.ifood_merchants(merchant_id,store_id,test_only,enabled) values('ac600000-0000-0000-0000-000000000001','ac200000-0000-0000-0000-000000000001',true,true);
insert into pitacco_private.integration_lalamove_merchant_setup(store_id,environment,account_fingerprint,receiver_id,credential_revision,city_count,receiver_enabled,webhook_verified) values('ac200000-0000-0000-0000-000000000001','sandbox',repeat('a',64),'ac400000-0000-0000-0000-000000000001',1,1,true,true);
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('lalamove','sandbox','ac200000-0000-0000-0000-000000000001',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
insert into pitacco_private.integration_store_connection(store_id,provider,store_eligible,connected,credentials_verified,store_enabled,capabilities) values('ac200000-0000-0000-0000-000000000001','lalamove',true,true,true,false,array['delivery.quote','delivery.dispatch']);
insert into pitacco_private.integration_lalamove_quote_service(store_id,environment,credential_revision,account_fingerprint,store_city,store_state,city_code,service_type,vehicle,enabled) values('ac200000-0000-0000-0000-000000000001','sandbox',1,repeat('a',64),'Nova Iguaçu','RJ','BR_RIO','MOTORCYCLE','moto',true);
insert into pitacco_private.integration_lalamove_quote_service(store_id,environment,credential_revision,account_fingerprint,store_city,store_state,city_code,service_type,vehicle,enabled) values('ac200000-0000-0000-0000-000000000001','sandbox',1,repeat('a',64),'Nova Iguaçu','RJ','BR_RIO','BICYCLE','bike',true);
select set_config('test.synthetic_lala_hash',pitacco_private.integration_hub_order_fingerprint('ac200000-0000-0000-0000-000000000001','ac300000-0000-0000-0000-000000000001'),true);
do $test$ begin
 assert not has_function_privilege('authenticated','public.pitacco_lalamove_sandbox_quote_record(uuid,uuid,uuid,uuid,text,text,jsonb,text,timestamptz)','execute');
 assert not has_function_privilege('authenticated','public.pitacco_lalamove_sandbox_prepare(uuid,uuid,text)','execute');
end $test$;
set local role service_role;
do $test$ declare s uuid:='ac200000-0000-0000-0000-000000000001';o uuid:='ac300000-0000-0000-0000-000000000001';a uuid:='ac100000-0000-0000-0000-000000000001';f text:=current_setting('test.synthetic_lala_hash');q jsonb;j jsonb;begin
 assert public.pitacco_lalamove_sandbox_prepare(s,o,f);
 begin perform public.pitacco_lalamove_sandbox_prepare(s,o,repeat('b',64));raise exception 'changed order accepted';exception when serialization_failure then null;end;
 q:=jsonb_build_object('provider','lalamove','environment','sandbox','storeId',s,'orderId',o,'externalOrderId','pitacco-test-'||o::text,'accountFingerprint',repeat('a',64),'credentialRevision',1,'routeRevision',1,'vehicleVerified',true,'currency','BRL','estimateId','fixture-quote-1','vehicle','moto','serviceType','MOTORCYCLE','distanceMeters',2400,'feeCents',900,'createdAt',floor(extract(epoch from clock_timestamp())*1000)::bigint,'expiresAt',floor(extract(epoch from clock_timestamp()+interval '4 minutes')*1000)::bigint,'stopIds',jsonb_build_array('fixture-a','fixture-b'));
 begin perform public.pitacco_lalamove_sandbox_quote_record(s,o,a,a,repeat('b',64),'BR_RIO',q,repeat('c',64),now()+interval '1 hour');raise exception 'changed order accepted';exception when serialization_failure then null;end;
 begin perform public.pitacco_lalamove_sandbox_quote_record(s,o,a,a,f,'BR_RIO',q||'{"distanceMeters":7001}',repeat('c',64),now()+interval '1 hour');raise exception 'distance accepted';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_lalamove_sandbox_quote_record(s,o,a,a,f,'BR_RIO',q||'{"vehicle":"bike","serviceType":"BICYCLE","distanceMeters":3001}',repeat('c',64),now()+interval '1 hour');raise exception 'bike distance accepted';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_lalamove_sandbox_quote_record(s,o,a,a,f,'BR_RIO',q||'{"vehicle":"bike","distanceMeters":2400}',repeat('c',64),now()+interval '1 hour');raise exception 'incorrect vehicle mapping accepted';exception when insufficient_privilege then null;end;
 j:=public.pitacco_lalamove_sandbox_quote_record(s,o,a,a,f,'BR_RIO',q,repeat('c',64),now()+interval '1 hour');
 assert j->>'feeCents'='900' and j->>'providerCalled'='false';
 begin perform public.pitacco_lalamove_sandbox_quote_record(s,o,a,a,f,'BR_RIO',q||'{"environment":"production"}',repeat('c',64),now()+interval '1 hour');raise exception 'production quote accepted';exception when invalid_parameter_value then null;end;
 perform set_config('test.synthetic_lala_quote',j->>'quoteId',true);
end $test$;
reset role;
do $test$ begin
 assert exists(select 1 from pitacco_private.integration_hub_sandbox_fixture where quote_id=current_setting('test.synthetic_lala_quote')::uuid and contact_fingerprint=repeat('c',64));
 assert not exists(select 1 from pitacco_private.integration_hub_dispatch where quote_id=current_setting('test.synthetic_lala_quote')::uuid);
 assert (select not store_enabled from pitacco_private.integration_store_connection where store_id='ac200000-0000-0000-0000-000000000001' and provider='lalamove');
end $test$;
rollback;
