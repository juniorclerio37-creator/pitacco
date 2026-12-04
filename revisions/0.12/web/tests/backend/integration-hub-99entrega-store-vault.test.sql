begin;
insert into auth.users(id,email,email_confirmed_at) values('ad100000-0000-0000-0000-000000000001','99-scope@example.invalid',now());
insert into auth.sessions(id,user_id) values('ad100000-0000-0000-0000-000000000001','ad100000-0000-0000-0000-000000000001') on conflict do nothing;
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('ad100000-0000-0000-0000-000000000001',sha256(convert_to('99-scope','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
insert into public.stores(id,name) values('ad200000-0000-0000-0000-000000000001','99 sandbox A'),('ad200000-0000-0000-0000-000000000002','99 sandbox B');
insert into public.store_members(store_id,user_id,role) values('ad200000-0000-0000-0000-000000000001','ad100000-0000-0000-0000-000000000001','gestor');
select set_config('request.jwt.claim.sub','ad100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal1","session_id":"ad100000-0000-0000-0000-000000000001"}',true);
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_99entrega_store_vault_status('ad200000-0000-0000-0000-000000000001');raise exception 'MFA bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"ad100000-0000-0000-0000-000000000001"}',true);
do $test$ declare s uuid:='ad200000-0000-0000-0000-000000000001';j jsonb;begin
 begin perform public.pitacco_99entrega_store_vault_claim('ad200000-0000-0000-0000-000000000002',0,'save');raise exception 'cross store';exception when insufficient_privilege then null;end;
 assert public.pitacco_99entrega_store_vault_status(s)->>'configured'='false';
 j:=public.pitacco_99entrega_store_vault_claim(s,0,'save');
 assert j->>'store_id'=s::text;
 perform set_config('test.store99_claim',j->>'claim',true);
end $test$;
reset role;
set local role service_role;
do $test$ declare j jsonb;begin
 j:=public.pitacco_99entrega_vault_commit(current_setting('test.store99_claim')::uuid,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
 assert j->>'store_id'='ad200000-0000-0000-0000-000000000001';
end $test$;
reset role;
do $test$ begin
 assert not exists(select 1 from pitacco_private.integration_credential_vault where provider='99entrega' and store_id is null);
 assert not exists(select 1 from pitacco_private.integration_credential_vault where provider='99entrega' and store_id='ad200000-0000-0000-0000-000000000002');
 assert exists(select 1 from pitacco_private.integration_vault_audit where store_id='ad200000-0000-0000-0000-000000000001');
end $test$;
update pitacco_private.integration_vault_claim set created_at=now()-interval '31 seconds' where id=current_setting('test.store99_claim')::uuid;
set local role authenticated;
do $test$ declare s uuid:='ad200000-0000-0000-0000-000000000001';j jsonb;begin
 assert public.pitacco_99entrega_store_vault_status(s)->>'configured'='true';
 assert public.pitacco_99entrega_vault_status()->>'configured'='false';
 j:=public.pitacco_99entrega_store_vault_claim(s,1,'retest');
 perform set_config('test.store99_retest',j->>'claim',true);
end $test$;
reset role;
set local role service_role;
do $test$ begin
 assert public.pitacco_99entrega_vault_retest_read(current_setting('test.store99_retest')::uuid)->>'store_id'='ad200000-0000-0000-0000-000000000001';
end $test$;
reset role;
insert into pitacco_private.integration_webhook_account(id,provider,environment,store_id,account_reference,signature_encoding,verified_at,enabled,sandbox_credential_revision,sandbox_credential_verified_at) values('ad300000-0000-0000-0000-000000000001','99entrega','sandbox','ad200000-0000-0000-0000-000000000001','fixture-store99','base64',now(),true,1,now());
set local role service_role;
do $test$ declare a uuid:='ad300000-0000-0000-0000-000000000001';s uuid:='ad200000-0000-0000-0000-000000000001';t bigint:=floor(extract(epoch from now()));begin
 assert public.pitacco_99entrega_webhook_context(a,s,1)->>'store_id'=s::text;
 assert public.pitacco_99entrega_store_bound_sandbox_credential(a,s,1)->>'storeId'=s::text;
 assert public.pitacco_99entrega_store_bound_sandbox_credential(a,'ad200000-0000-0000-0000-000000000002',1) is null;
 assert public.pitacco_99entrega_bound_sandbox_credential(a,1) is null;
 assert public.pitacco_99entrega_webhook_context(a,null,null) is null;
 assert public.pitacco_99entrega_webhook_context(a,s,2) is null;
 begin perform public.pitacco_99entrega_scoped_inbox_record(a,s,1,'hex','wrong-encoding','DriverAccepted',t,'fixture-order',null,null);raise exception 'wrong encoding accepted';exception when insufficient_privilege then null;end;
 assert public.pitacco_99entrega_scoped_inbox_record(a,s,1,'base64','store-event','DriverAccepted',t,'fixture-order',null,null)->>'recorded'='true';
end $test$;
reset role;
set local role authenticated;
do $test$ begin
 assert public.pitacco_owner_99entrega_store_webhook_status('ad200000-0000-0000-0000-000000000001')->>'account_bound'='true';
 assert public.pitacco_owner_99entrega_store_webhook_status('ad200000-0000-0000-0000-000000000001')->>'received_24h'='1';
 assert public.pitacco_owner_99entrega_store_quote_authorize('ad200000-0000-0000-0000-000000000001')->>'authorized'='true';
 assert public.pitacco_owner_99entrega_quote_authorize()->>'authorized'='false';
 begin perform public.pitacco_owner_99entrega_store_quote_authorize('ad200000-0000-0000-0000-000000000002');raise exception 'cross store';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare a uuid:='ad300000-0000-0000-0000-000000000001';s uuid:='ad200000-0000-0000-0000-000000000001';u uuid:='ad100000-0000-0000-0000-000000000001';o uuid:='ad400000-0000-0000-0000-000000000001';j jsonb;begin
 j:=public.pitacco_99entrega_store_quote_record(s,u,u,a,1,o,'pitacco-test-'||o::text,'store-quote',900,now(),now()+interval '5 minutes',repeat('a',64));
 assert j->>'storeId'=s::text;
 perform set_config('test.store99_quote',j->>'quoteId',true);
 begin perform public.pitacco_99entrega_dispatch_reserve((j->>'quoteId')::uuid,900,repeat('a',64));raise exception 'store quote allowed through global reserve';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role authenticated;
do $test$ declare s uuid:='ad200000-0000-0000-0000-000000000001';q uuid:=current_setting('test.store99_quote')::uuid;j jsonb;begin
 begin perform public.pitacco_owner_99entrega_store_reserve(s,q,899,true);raise exception 'fee mismatch';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_owner_99entrega_store_reserve('ad200000-0000-0000-0000-000000000002',q,900,true);raise exception 'cross store';exception when insufficient_privilege then null;end;
 j:=public.pitacco_owner_99entrega_store_reserve(s,q,900,true);
 assert j->>'storeId'=s::text and j->>'state'='reserved' and j->>'provider_called'='false';
 j:=public.pitacco_owner_99entrega_store_send_authorize(s,q,900,true);
 perform set_config('test.store99_reservation',j->>'reservation_id',true);
 assert j->>'storeId'=s::text;
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='ad200000-0000-0000-0000-000000000001';r uuid:=current_setting('test.store99_reservation')::uuid;begin
 assert public.pitacco_99entrega_portal_dispatch_context(r) is null;
 assert public.pitacco_99entrega_store_portal_dispatch_context(s,r)->>'storeId'=s::text;
 begin perform public.pitacco_99entrega_dispatch_begin(r);raise exception 'global send accepted';exception when insufficient_privilege then null;end;
 assert public.pitacco_99entrega_store_dispatch_begin(s,r)->>'state'='sending';
 assert public.pitacco_99entrega_dispatch_finish(r,null)->>'state'='uncertain';
 begin perform public.pitacco_99entrega_store_dispatch_begin(s,r);raise exception 'replay accepted';exception when insufficient_privilege then null;end;
end $test$;
reset role;
-- A second synthetic scenario exercises submitted, cancelled and observed;
-- the first remains uncertain and cannot be reused.
set local role service_role;
do $test$ declare a uuid:='ad300000-0000-0000-0000-000000000001';s uuid:='ad200000-0000-0000-0000-000000000001';u uuid:='ad100000-0000-0000-0000-000000000001';o uuid:='ad400000-0000-0000-0000-000000000002';j jsonb;begin
 j:=public.pitacco_99entrega_store_quote_record(s,u,u,a,1,o,'pitacco-test-'||o::text,'store-cancel-quote',900,now(),now()+interval '5 minutes',repeat('b',64));
 perform set_config('test.store99_cancel_quote',j->>'quoteId',true);
end $test$;
reset role;
set local role authenticated;
do $test$ declare s uuid:='ad200000-0000-0000-0000-000000000001';q uuid:=current_setting('test.store99_cancel_quote')::uuid;j jsonb;begin
 perform public.pitacco_owner_99entrega_store_reserve(s,q,900,true);
 j:=public.pitacco_owner_99entrega_store_send_authorize(s,q,900,true);
 perform set_config('test.store99_cancel_reservation',j->>'reservation_id',true);
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='ad200000-0000-0000-0000-000000000001';r uuid:=current_setting('test.store99_cancel_reservation')::uuid;begin
 perform public.pitacco_99entrega_store_dispatch_begin(s,r);
 assert public.pitacco_99entrega_dispatch_finish(r,'fixture-store-cancel')->>'state'='submitted';
end $test$;
reset role;
update pitacco_private.integration_dispatch_test_quote set expires_at=now()-interval '1 second' where id=current_setting('test.store99_cancel_quote')::uuid;
set local role authenticated;
do $test$ declare s uuid:='ad200000-0000-0000-0000-000000000001';q uuid:=current_setting('test.store99_cancel_quote')::uuid;j jsonb;begin
 begin perform public.pitacco_owner_99entrega_store_cancel_authorize(s,q,true,false,false);raise exception 'missing custody';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_owner_99entrega_cancel_authorize(q,true,true,false);raise exception 'global cancel accepted';exception when insufficient_privilege then null;end;
 j:=public.pitacco_owner_99entrega_store_cancel_authorize(s,q,true,true,false);
 perform set_config('test.store99_cancel_intent',j->>'intent_id',true);
end $test$;
reset role;
set local role service_role;
do $test$ declare s uuid:='ad200000-0000-0000-0000-000000000001';i uuid:=current_setting('test.store99_cancel_intent')::uuid;j jsonb;e jsonb;p uuid;begin
 assert public.pitacco_99entrega_test_cancel_context(i) is null;
 j:=public.pitacco_99entrega_store_cancel_context(s,i);
 assert j->>'storeId'=s::text;
 e:=jsonb_build_object('accountId',j->>'accountId','externalOrderId',j->>'externalOrderId','orderId',j->>'orderId','revision',j->'revision','status','waiting','replacementId',null);
 p:=(public.pitacco_99entrega_store_cancel_begin(s,i,e)->>'permitId')::uuid;
 assert public.pitacco_99entrega_test_cancel_finish(i,p,'uncertain')->>'allowNewDispatch'='false';
 assert public.pitacco_99entrega_test_cancel_reconcile_context(i) is null;
 assert public.pitacco_99entrega_store_cancel_reconcile_finish(s,i,e||'{"status":"canceled"}')->>'state'='cancellation_observed';
end $test$;
reset role;
update pitacco_private.integration_credential_vault set revoked_at=now() where provider='99entrega' and store_id='ad200000-0000-0000-0000-000000000001';
set local role service_role;
do $test$ begin
 assert public.pitacco_99entrega_webhook_context('ad300000-0000-0000-0000-000000000001','ad200000-0000-0000-0000-000000000001',1) is null;
end $test$;
reset role;
rollback;
