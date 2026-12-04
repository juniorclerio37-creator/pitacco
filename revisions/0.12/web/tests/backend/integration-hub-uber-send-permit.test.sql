begin;
insert into auth.users(id,email,email_confirmed_at) values('bb100000-0000-0000-0000-000000000001','reconcile-fixture@example.invalid',now());
insert into auth.sessions(id,user_id) values('bb100000-0000-0000-0000-000000000001','bb100000-0000-0000-0000-000000000001') on conflict do nothing;
insert into public.stores(id,name) values('bb200000-0000-0000-0000-000000000001','Sandbox reconciliation');
insert into public.store_members(store_id,user_id,role) values('bb200000-0000-0000-0000-000000000001','bb100000-0000-0000-0000-000000000001','gestor');
select set_config('request.jwt.claim.sub','bb100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"sub":"bb100000-0000-0000-0000-000000000001","role":"authenticated","session_id":"bb100000-0000-0000-0000-000000000001"}',true);
select public.pitacco_merchant_confirm_plan_change('bb200000-0000-0000-0000-000000000001','free','2026-11-24-v4');
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values('bb300000-0000-0000-0000-000000000001','bb200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','ready','{}');
insert into pitacco_private.integration_uber_merchant_setup(store_id,environment,customer_id,client_fingerprint,receiver_id,credential_revision,receiver_enabled,webhook_verified_at) values('bb200000-0000-0000-0000-000000000001','sandbox','bb700000-0000-0000-0000-000000000001',repeat('a',64),'bb400000-0000-0000-0000-000000000001',1,true,now());
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('uber-direct','sandbox','bb200000-0000-0000-0000-000000000001',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
insert into pitacco_private.integration_hub_quote(id,store_id,order_id,provider,environment,account_reference,credential_revision,connection_revision,release_revision,route_revision,order_fingerprint,route_meters,provider_quote,external_reference,vehicle,fee_cents,quoted_at,expires_at,continuation) values('bb500000-0000-0000-0000-000000000001','bb200000-0000-0000-0000-000000000001','bb300000-0000-0000-0000-000000000001','uber-direct','sandbox','bb700000-0000-0000-0000-000000000001',1,1,1,1,pitacco_private.integration_hub_order_fingerprint('bb200000-0000-0000-0000-000000000001','bb300000-0000-0000-0000-000000000001'),2500,'dqt_fixture_quote','fixture_order','moto',900,now(),now()+interval '5 minutes','{}');

-- Explicit sandbox approval does not require production activation.
update pitacco_private.integration_provider_release set connector_ready=false,production_approved=false,platform_enabled=false where provider='uber-direct';
insert into pitacco_private.integration_store_connection(store_id,provider,store_eligible,connected,credentials_verified,store_enabled,capabilities) values('bb200000-0000-0000-0000-000000000001','uber-direct',true,true,true,false,array['delivery.quote','delivery.dispatch']);
-- No live grants: exercise only in rollback transaction.
do $test$ begin
 assert not has_function_privilege('authenticated','public.pitacco_delivery_hub_sandbox_reserve(uuid,uuid,uuid,bigint)','execute');
 assert not has_function_privilege('authenticated','public.pitacco_delivery_hub_sandbox_begin(uuid,text)','execute');
 assert not has_table_privilege('service_role','pitacco_private.integration_hub_sandbox_fixture','insert');
 assert not has_function_privilege('authenticated','pitacco_private.integration_hub_sandbox_dispatch_scope(uuid)','execute');
end $test$;
grant execute on function public.pitacco_delivery_hub_sandbox_reserve(uuid,uuid,uuid,bigint),public.pitacco_delivery_hub_release_unsent(uuid,uuid,uuid) to authenticated;
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_delivery_hub_sandbox_reserve('bb200000-0000-0000-0000-000000000001','bb300000-0000-0000-0000-000000000001','bb500000-0000-0000-0000-000000000001',900);raise exception 'unapproved scenario';exception when insufficient_privilege then null;end;
end $test$;
reset role;
insert into pitacco_private.integration_hub_sandbox_fixture(quote_id,contact_fingerprint,approved_until) values('bb500000-0000-0000-0000-000000000001',repeat('c',64),now()+interval '5 minutes');
set local role authenticated;
do $test$ declare s uuid:='bb200000-0000-0000-0000-000000000001';o uuid:='bb300000-0000-0000-0000-000000000001';q uuid:='bb500000-0000-0000-0000-000000000001';j jsonb;begin
 begin perform public.pitacco_delivery_hub_sandbox_reserve(s,o,q,899);raise exception 'wrong fee';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_delivery_hub_sandbox_reserve(s,o,q,900);
 assert j->>'state'='reserved';
 perform set_config('pitacco.test_send_reservation',j->>'reservationId',true);
 begin perform public.pitacco_delivery_hub_sandbox_reserve(s,o,q,900);raise exception 'duplicate reservation';exception when unique_violation then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare d uuid:=current_setting('pitacco.test_send_reservation')::uuid;j jsonb;p uuid;begin
 begin perform public.pitacco_delivery_hub_sandbox_begin(d,repeat('d',64));raise exception 'wrong contact';exception when insufficient_privilege then null;end;
 j:=public.pitacco_delivery_hub_sandbox_begin(d,repeat('c',64));
 assert j->>'state'='sending' and j->>'feeCents'='900' and j->>'environment'='sandbox' and j->>'contactFingerprint'=repeat('c',64);
 assert j->>'clientFingerprint'=repeat('a',64) and j->>'vehicle'='moto' and j->>'accountReference'='bb700000-0000-0000-0000-000000000001' and j->>'externalOrderId'='fixture_order';
 p:=(j->>'permitId')::uuid;
 begin perform public.pitacco_delivery_hub_sandbox_finish(d,p,'123','submitted');raise exception 'foreign provider reference';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_delivery_hub_sandbox_begin(d,repeat('c',64));raise exception 'duplicate send';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_delivery_hub_sandbox_finish(d,gen_random_uuid(),'del_fixture','submitted');raise exception 'wrong permit';exception when insufficient_privilege then null;end;
 j:=public.pitacco_delivery_hub_sandbox_finish(d,p,null,'uncertain');
 assert j->>'state'='uncertain';
 assert public.pitacco_delivery_hub_sandbox_finish(d,p,null,'uncertain')->>'state'='uncertain';
 begin perform public.pitacco_delivery_hub_sandbox_finish(d,p,'del_fixture','submitted');raise exception 'uncertain overwritten';exception when object_not_in_prerequisite_state then null;end;
end $test$;
reset role;
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_delivery_hub_release_unsent('bb200000-0000-0000-0000-000000000001','bb300000-0000-0000-0000-000000000001',current_setting('pitacco.test_send_reservation')::uuid);raise exception 'uncertain released';exception when object_not_in_prerequisite_state then null;end;
end $test$;
reset role;
do $test$ begin
 assert (select state='uncertain' from pitacco_private.integration_hub_dispatch where id=current_setting('pitacco.test_send_reservation')::uuid);
 assert (select status='accepted' from public.orders where id='bb300000-0000-0000-0000-000000000001');
 assert (select not connector_ready and not production_approved and not platform_enabled from pitacco_private.integration_provider_release where provider='uber-direct');
 assert not (select store_enabled from pitacco_private.integration_store_connection where store_id='bb200000-0000-0000-0000-000000000001' and provider='uber-direct');
end $test$;
rollback;
