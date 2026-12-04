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

insert into pitacco_private.integration_lalamove_merchant_setup(store_id,environment,account_fingerprint,credential_revision,city_count) values('ab200000-0000-0000-0000-000000000001','production',repeat('a',64),1,1);
insert into pitacco_private.integration_uber_merchant_setup(store_id,environment,customer_id,client_fingerprint,credential_revision) values('ab200000-0000-0000-0000-000000000001','production','ab700000-0000-0000-0000-000000000001',repeat('b',64),1);
insert into pitacco_private.integration_hub_quote(id,store_id,order_id,provider,environment,account_reference,credential_revision,connection_revision,release_revision,route_revision,order_fingerprint,route_meters,provider_quote,external_reference,vehicle,fee_cents,quoted_at,expires_at)
select q.id::uuid,'ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001',q.provider,q.environment,q.account_reference,1,1,1,1,pitacco_private.integration_hub_order_fingerprint('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001'),2500,q.estimate,'fixture_order',q.vehicle,q.fee,now()+q.start_delta,now()+q.end_delta
from (values
 ('ab500000-0000-0000-0000-000000000001','lalamove','production',repeat('a',64),'quote_current','moto',900,interval '0 minutes',interval '4 minutes'),
 ('ab500000-0000-0000-0000-000000000002','lalamove','production',repeat('a',64),'quote_expired','bike',100,interval '-6 minutes',interval '-1 minute'),
 ('ab500000-0000-0000-0000-000000000003','lalamove','sandbox',repeat('a',64),'quote_sandbox','bike',100,interval '0 minutes',interval '4 minutes'),
 ('ab500000-0000-0000-0000-000000000004','uber-direct','production','ab700000-0000-0000-0000-000000000001','dqt_current','moto',1200,interval '0 minutes',interval '10 minutes'),
 ('ab500000-0000-0000-0000-000000000005','lalamove','production',repeat('c',64),'quote_wrong_account','bike',200,interval '0 minutes',interval '4 minutes')
) q(id,provider,environment,account_reference,estimate,vehicle,fee,start_delta,end_delta);
set local role authenticated;
do $test$ declare s uuid:='ab200000-0000-0000-0000-000000000001';o uuid:='ab300000-0000-0000-0000-000000000001';j jsonb;begin
 j:=public.pitacco_merchant_delivery_quote_preview(s,o);
 assert j->>'available'='true' and j->>'operational'='false' and jsonb_array_length(j->'quotes')=2;
 assert j->'quotes'->0->>'quoteId'='ab500000-0000-0000-0000-000000000001';
 assert j->'quotes'->1->>'quoteId'='ab500000-0000-0000-0000-000000000004';
 assert not (j->'quotes'->0 ? 'accountReference') and not (j->'quotes'->0 ? 'provider_quote');
 begin perform public.pitacco_merchant_delivery_quote_preview(s,'ab300000-0000-0000-0000-000000000002');raise exception 'cross-store read';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_merchant_delivery_quote_preview(s,'ab300000-0000-0000-0000-000000000003');raise exception 'marketplace read';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update pitacco_private.integration_provider_release set platform_enabled=false where provider='uber-direct';
set local role authenticated;
do $test$ begin
 assert jsonb_array_length(public.pitacco_merchant_delivery_quote_preview('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001')->'quotes')=1;
end $test$;
reset role;
update public.orders set receipt='{"address":"new fixture"}' where id='ab300000-0000-0000-0000-000000000001';
set local role authenticated;
do $test$ begin
 assert jsonb_array_length(public.pitacco_merchant_delivery_quote_preview('ab200000-0000-0000-0000-000000000001','ab300000-0000-0000-0000-000000000001')->'quotes')=0;
end $test$;
reset role;
rollback;
