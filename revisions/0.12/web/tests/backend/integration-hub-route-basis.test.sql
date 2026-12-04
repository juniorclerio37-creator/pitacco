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
 assert j->>'ownPriority'='true' and jsonb_array_length(j->'quotes')=0;
 assert public.pitacco_merchant_delivery_quote_authorize(s,o)->>'reason'='own_priority';
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';a uuid:='ab100000-0000-0000-0000-000000000001';begin
 assert public.pitacco_delivery_hub_route_basis(s,o,a,a) is null;
 begin perform public.pitacco_delivery_hub_partner_quote_record(s,o,'production',a,a,current_setting('pitacco.order_fingerprint_fixture'),current_setting('pitacco.route_basis_fixture'),1,'[]'::jsonb);raise exception 'own fleet priority bypass';exception when serialization_failure then null;end;
end $test$;
reset role;
update public.couriers set available=false where id='ad200000-0000-0000-0000-000000000001';
set local role authenticated;
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';begin
 assert public.pitacco_merchant_delivery_quote_authorize(s,o)->>'available'='true';
 assert jsonb_array_length(public.pitacco_merchant_delivery_quote_preview(s,o)->'quotes')=1;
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
