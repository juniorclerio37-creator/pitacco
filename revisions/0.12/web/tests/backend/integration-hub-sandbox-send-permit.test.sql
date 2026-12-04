begin;
insert into auth.users(id,email,email_confirmed_at) values('bb100000-0000-0000-0000-000000000001','reconcile-fixture@example.invalid',now());
insert into auth.sessions(id,user_id) values('bb100000-0000-0000-0000-000000000001','bb100000-0000-0000-0000-000000000001') on conflict do nothing;
insert into public.stores(id,name) values('bb200000-0000-0000-0000-000000000001','Sandbox reconciliation');
insert into public.store_members(store_id,user_id,role) values('bb200000-0000-0000-0000-000000000001','bb100000-0000-0000-0000-000000000001','gestor');
select set_config('request.jwt.claim.sub','bb100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"sub":"bb100000-0000-0000-0000-000000000001","role":"authenticated","session_id":"bb100000-0000-0000-0000-000000000001"}',true);
select public.pitacco_merchant_confirm_plan_change('bb200000-0000-0000-0000-000000000001','free','2026-11-24-v4');
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values('bb300000-0000-0000-0000-000000000001','bb200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','ready','{}');
insert into pitacco_private.integration_lalamove_merchant_setup(store_id,environment,account_fingerprint,receiver_id,credential_revision,city_count,receiver_enabled,webhook_verified) values('bb200000-0000-0000-0000-000000000001','sandbox',repeat('a',64),'bb400000-0000-0000-0000-000000000001',1,1,true,true);
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('lalamove','sandbox','bb200000-0000-0000-0000-000000000001',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
insert into pitacco_private.integration_hub_quote(id,store_id,order_id,provider,environment,account_reference,credential_revision,connection_revision,release_revision,route_revision,order_fingerprint,route_meters,provider_quote,external_reference,vehicle,fee_cents,quoted_at,expires_at,continuation) values('bb500000-0000-0000-0000-000000000001','bb200000-0000-0000-0000-000000000001','bb300000-0000-0000-0000-000000000001','lalamove','sandbox',repeat('a',64),1,1,1,1,pitacco_private.integration_hub_order_fingerprint('bb200000-0000-0000-0000-000000000001','bb300000-0000-0000-0000-000000000001'),2500,'fixture_quote','fixture_order','moto',900,now(),now()+interval '5 minutes','{"serviceType":"MOTORCYCLE","stopIds":["stop-a","stop-b"]}');

-- Explicit sandbox approval does not require production activation.
update pitacco_private.integration_provider_release set connector_ready=false,production_approved=false,platform_enabled=false where provider='lalamove';
insert into pitacco_private.integration_store_connection(store_id,provider,store_eligible,connected,credentials_verified,store_enabled,capabilities) values('bb200000-0000-0000-0000-000000000001','lalamove',true,true,true,false,array['delivery.quote','delivery.dispatch']);
-- No live grants: exercise only in rollback transaction.
do $test$ begin
 assert not has_function_privilege('authenticated','public.pitacco_delivery_hub_sandbox_reserve(uuid,uuid,uuid,bigint)','execute');
 assert not has_function_privilege('anon','public.pitacco_owner_delivery_sandbox_reserve(uuid,text,uuid,bigint,boolean)','execute');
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
do $test$ begin
 begin perform public.pitacco_owner_delivery_sandbox_reserve('bb200000-0000-0000-0000-000000000001','lalamove','bb500000-0000-0000-0000-000000000001',900,true);raise exception 'nonowner reserve';exception when insufficient_privilege then null;end;
end $test$;
reset role;
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('bb100000-0000-0000-0000-000000000001',sha256(convert_to('sandbox-reservation-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"bb100000-0000-0000-0000-000000000001"}',true);
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_owner_delivery_sandbox_reserve('bb200000-0000-0000-0000-000000000001','lalamove','bb500000-0000-0000-0000-000000000001',900,true);raise exception 'MFA bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"bb100000-0000-0000-0000-000000000001"}',true);
do $test$ declare s uuid:='bb200000-0000-0000-0000-000000000001';o uuid:='bb300000-0000-0000-0000-000000000001';q uuid:='bb500000-0000-0000-0000-000000000001';j jsonb;begin
 begin perform public.pitacco_delivery_hub_sandbox_reserve(s,o,q,899);raise exception 'wrong fee';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_owner_delivery_sandbox_reserve(s,'uber-direct',q,900,true);raise exception 'wrong provider';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_owner_delivery_sandbox_reserve(s,'lalamove',q,899,true);raise exception 'wrong fee';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_owner_delivery_sandbox_reserve(s,'lalamove',q,900,false);raise exception 'no consent';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_owner_delivery_sandbox_reserve(s,'lalamove',q,900,true);
 assert j->>'state'='reserved' and j->>'provider_called'='false' and j->>'environment'='sandbox';
 perform set_config('pitacco.test_send_reservation',j->>'reservation_id',true);
 assert public.pitacco_owner_delivery_sandbox_send_authorize(s,'lalamove',q,900,true)->>'reservation_id'=j->>'reservation_id';
 begin perform public.pitacco_owner_delivery_sandbox_send_authorize(s,'lalamove',q,899,true);raise exception 'wrong send fee';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_owner_delivery_sandbox_send_authorize(s,'lalamove',q,900,false);raise exception 'send without consent';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_delivery_hub_sandbox_reserve(s,o,q,900);raise exception 'duplicate reservation';exception when unique_violation then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare d uuid:=current_setting('pitacco.test_send_reservation')::uuid;j jsonb;p uuid;begin
 j:=public.pitacco_delivery_hub_sandbox_dispatch_context(d);
 assert j->>'reservationId'=d::text and j->>'provider'='lalamove' and j->>'feeCents'='900' and j->'account'->>'revision'='1' and j->'account'?'envelope';
 begin perform public.pitacco_delivery_hub_sandbox_begin(d,repeat('d',64));raise exception 'wrong contact';exception when insufficient_privilege then null;end;
 j:=public.pitacco_delivery_hub_sandbox_begin(d,repeat('c',64));
 assert j->>'state'='sending' and j->>'feeCents'='900' and j->>'environment'='sandbox' and j->>'contactFingerprint'=repeat('c',64);
 assert j->'stopIds'='["stop-a","stop-b"]'::jsonb and j->>'vehicle'='moto';
 p:=(j->>'permitId')::uuid;
 assert public.pitacco_delivery_hub_sandbox_dispatch_context(d) is null;
 begin perform public.pitacco_delivery_hub_sandbox_begin(d,repeat('c',64));raise exception 'duplicate send';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_delivery_hub_sandbox_finish(d,gen_random_uuid(),'123','submitted');raise exception 'wrong permit';exception when insufficient_privilege then null;end;
 j:=public.pitacco_delivery_hub_sandbox_finish(d,p,null,'uncertain');
 assert j->>'state'='uncertain';
 assert public.pitacco_delivery_hub_sandbox_finish(d,p,null,'uncertain')->>'state'='uncertain';
 begin perform public.pitacco_delivery_hub_sandbox_finish(d,p,'123','submitted');raise exception 'uncertain overwritten';exception when object_not_in_prerequisite_state then null;end;
end $test$;
reset role;
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_owner_delivery_sandbox_send_authorize('bb200000-0000-0000-0000-000000000001','lalamove','bb500000-0000-0000-0000-000000000001',900,true);raise exception 'uncertain send reauthorized';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_delivery_hub_release_unsent('bb200000-0000-0000-0000-000000000001','bb300000-0000-0000-0000-000000000001',current_setting('pitacco.test_send_reservation')::uuid);raise exception 'uncertain released';exception when object_not_in_prerequisite_state then null;end;
end $test$;
reset role;
do $test$ begin
 assert (select state='uncertain' from pitacco_private.integration_hub_dispatch where id=current_setting('pitacco.test_send_reservation')::uuid);
 assert (select status='accepted' from public.orders where id='bb300000-0000-0000-0000-000000000001');
 assert (select not connector_ready and not production_approved and not platform_enabled from pitacco_private.integration_provider_release where provider='lalamove');
 assert not (select store_enabled from pitacco_private.integration_store_connection where store_id='bb200000-0000-0000-0000-000000000001' and provider='lalamove');
end $test$;
rollback;
