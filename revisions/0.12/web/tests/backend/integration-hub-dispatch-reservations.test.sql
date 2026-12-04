begin;
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('99entrega','sandbox',null,1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
insert into pitacco_private.integration_webhook_account(id,provider,environment,account_reference,signature_encoding,verified_at,enabled) values
 ('f9200000-0000-0000-0000-000000000001','99entrega','sandbox','dispatch-fixture','base64',now(),true);
update pitacco_private.integration_webhook_account set sandbox_credential_revision=1,sandbox_credential_verified_at=now() where id='f9200000-0000-0000-0000-000000000001';
insert into pitacco_private.integration_dispatch_test_quote(id,account_id,test_order_id,provider,external_reference,estimate_reference,fee_cents,expires_at,request_fingerprint) values
 ('f9300000-0000-0000-0000-000000000001','f9200000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000001','99entrega','fixture-ext-1','estimate-1',800,now()+interval '10 minutes',repeat('a',64)),
 ('f9300000-0000-0000-0000-000000000002','f9200000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000001','99entrega','fixture-ext-1','estimate-2',900,now()+interval '10 minutes',repeat('b',64)),
 ('f9300000-0000-0000-0000-000000000003','f9200000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000002','99entrega','fixture-ext-2','estimate-3',800,now()-interval '1 minute',repeat('c',64));
set local role service_role;
do $test$ begin
 assert public.pitacco_99entrega_bound_sandbox_credential('f9200000-0000-0000-0000-000000000001',2) is null;
 begin perform public.pitacco_99entrega_dispatch_reserve('f9300000-0000-0000-0000-000000000001',800,repeat('a',64));raise exception 'unbound historic quote accepted';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update pitacco_private.integration_dispatch_test_quote set credential_revision=1 where account_id='f9200000-0000-0000-0000-000000000001';
set local role service_role;
do $test$ declare r uuid; j jsonb;begin
 begin perform public.pitacco_99entrega_dispatch_reserve('f9300000-0000-0000-0000-000000000001',900,repeat('a',64));raise exception 'price mismatch accepted';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_99entrega_dispatch_reserve('f9300000-0000-0000-0000-000000000003',800,repeat('c',64));raise exception 'expired quote accepted';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_99entrega_dispatch_reserve('f9300000-0000-0000-0000-000000000001',800,repeat('a',64));r:=(j->>'reservation')::uuid;
 assert public.pitacco_99entrega_dispatch_begin(r)->>'state'='sending';
 begin perform public.pitacco_99entrega_dispatch_begin(r);raise exception 'duplicate send accepted';exception when insufficient_privilege then null;end;
 assert public.pitacco_99entrega_dispatch_finish(r,null)->>'state'='uncertain';
 begin perform public.pitacco_99entrega_dispatch_reserve('f9300000-0000-0000-0000-000000000002',900,repeat('b',64));raise exception 'second quote allowed after ambiguous request';exception when unique_violation then null;end;
end $test$;
reset role;
do $test$ begin
 assert (select count(*) from pitacco_private.integration_dispatch_test_reservation)=1;
 assert not has_function_privilege('authenticated','public.pitacco_99entrega_dispatch_reserve(uuid,bigint,text)','execute');
end $test$;
-- Separate synthetic reservation, never touches real merchant orders.
insert into pitacco_private.integration_dispatch_test_quote(id,account_id,test_order_id,provider,external_reference,estimate_reference,fee_cents,expires_at,request_fingerprint) values
 ('f9300000-0000-0000-0000-000000000004','f9200000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000003','99entrega','fixture-ext-3','estimate-4',800,now()+interval '10 minutes',repeat('d',64));
update pitacco_private.integration_dispatch_test_quote set credential_revision=1 where id='f9300000-0000-0000-0000-000000000004';
set local role service_role;
do $test$ declare r uuid;i uuid;p uuid;j jsonb;x jsonb;
begin
 r:=(public.pitacco_99entrega_dispatch_reserve('f9300000-0000-0000-0000-000000000004',800,repeat('d',64))->>'reservation')::uuid;
 perform public.pitacco_99entrega_dispatch_begin(r);
 perform public.pitacco_99entrega_dispatch_finish(r,'fixture-old');
 i:=(public.pitacco_99entrega_test_cancel_request(r,true)->>'intentId')::uuid;
 j:=public.pitacco_99entrega_test_cancel_context(i);
 x:=jsonb_build_object('accountId',j->>'accountId','externalOrderId',j->>'externalOrderId','orderId','fixture-new','revision',j->'revision','status','waiting','replacementId',null);
 p:=(public.pitacco_99entrega_test_cancel_begin(i,x)->>'permitId')::uuid;
 assert public.pitacco_99entrega_test_cancel_finish(i,p,'uncertain')->>'allowNewDispatch'='false';
 assert public.pitacco_99entrega_test_cancel_reconcile_finish(i,x)->>'committed'='false';
 x:=x||'{"status":"canceled"}'::jsonb;
 assert public.pitacco_99entrega_test_cancel_reconcile_finish(i,x||'{"replacementId":"fixture-next"}'::jsonb)->>'committed'='false';
 assert public.pitacco_99entrega_test_cancel_reconcile_finish(i,x||'{"orderId":"fixture-old"}'::jsonb)->>'committed'='false';
 j:=public.pitacco_99entrega_test_cancel_reconcile_finish(i,x);
 assert j->>'state'='cancellation_observed' and j->>'allowNewDispatch'='false';
end $test$;
reset role;
do $test$ begin
 assert (select state='submitted' from pitacco_private.integration_dispatch_test_reservation where external_reference='fixture-ext-3');
 assert not has_function_privilege('authenticated','public.pitacco_99entrega_test_cancel_reconcile_finish(uuid,jsonb)','execute');
end $test$;
insert into auth.users(id,email,email_confirmed_at) values('f9100000-0000-0000-0000-000000000001','evidence-001@example.invalid',now());
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('f9100000-0000-0000-0000-000000000001',sha256(convert_to('evidence-f9100000-0000-0000-0000-000000000001','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
select set_config('request.jwt.claim.sub','f9100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal2","session_id":"f9100000-0000-0000-0000-000000000001"}',true);
set local role authenticated;
do $test$ begin
 assert public.pitacco_owner_99entrega_quote_authorize()->>'credentialRevision'='1';
end $test$;
do $test$ declare j jsonb;v jsonb;begin
 j:=public.pitacco_owner_delivery_sandbox_evidence('99entrega');
 select value into v from jsonb_array_elements(j) where value->>'scenario_id'='f9300000-0000-0000-0000-000000000004';
 assert v->>'dispatch_recorded'='true' and v->>'tracking_recorded'='true' and v->>'cancellation_observed'='true' and v->>'cancellation_recorded'='false';
 assert v->'credential_revision'='null'::jsonb and not v?'quoted_at';
 select value into v from jsonb_array_elements(j) where value->>'scenario_id'='f9300000-0000-0000-0000-000000000001';
 assert v->>'dispatch_recorded'='false' and v->>'cancellation_observed'='false';
end $test$;
reset role;
do $test$ begin
 assert not has_function_privilege('anon','public.pitacco_owner_99entrega_quote_authorize()','execute');
 assert not has_function_privilege('authenticated','public.pitacco_99entrega_bound_sandbox_credential(uuid,bigint)','execute');
 assert not has_function_privilege('authenticated','public.pitacco_99entrega_test_quote_record(uuid,bigint,uuid,text,text,bigint,timestamptz,timestamptz,text)','execute');
end $test$;
set local role service_role;
do $test$ declare j jsonb;begin
 j:=public.pitacco_99entrega_test_quote_record('f9200000-0000-0000-0000-000000000001',1,'f9400000-0000-0000-0000-000000000009','pitacco-test-f9400000-0000-0000-0000-000000000009','estimate-9',900,now(),now()+interval '5 minutes',repeat('f',64));
 assert j->>'credentialRevision'='1' and j->>'environment'='sandbox';
 perform set_config('test.quote99_portal',j->>'quoteId',true);
 begin perform public.pitacco_99entrega_test_quote_record('f9200000-0000-0000-0000-000000000001',2,'f9400000-0000-0000-0000-000000000009','pitacco-test-f9400000-0000-0000-0000-000000000009','estimate-10',900,now(),now()+interval '5 minutes',repeat('f',64));raise exception 'wrong credential accepted';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role authenticated;
do $test$ declare q uuid:=current_setting('test.quote99_portal')::uuid;j jsonb;begin
 begin perform public.pitacco_owner_99entrega_reserve(q,899,true);raise exception 'wrong fee';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_owner_99entrega_reserve(q,900,false);raise exception 'missing consent';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_owner_99entrega_reserve(q,900,true);
 assert j->>'state'='reserved' and j->>'provider_called'='false';
 j:=public.pitacco_owner_99entrega_send_authorize(q,900,true);
 perform set_config('test.reserve99_portal',j->>'reservation_id',true);
 assert j->>'authorized'='true';
end $test$;
reset role;
set local role service_role;
do $test$ declare r uuid:=current_setting('test.reserve99_portal')::uuid;begin
 assert public.pitacco_99entrega_portal_dispatch_context(r)->>'credentialRevision'='1';
 assert public.pitacco_99entrega_dispatch_begin(r)->>'state'='sending';
 assert public.pitacco_99entrega_dispatch_finish(r,null)->>'state'='uncertain';
 assert public.pitacco_99entrega_portal_dispatch_context(r) is null;
end $test$;
reset role;
set local role authenticated;
do $test$ begin
 begin perform public.pitacco_owner_99entrega_send_authorize(current_setting('test.quote99_portal')::uuid,900,true);raise exception 'uncertain replay';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare j jsonb;begin
 j:=public.pitacco_99entrega_test_quote_record('f9200000-0000-0000-0000-000000000001',1,'f9400000-0000-0000-0000-000000000010','pitacco-test-f9400000-0000-0000-0000-000000000010','estimate-portal-cancel',900,now(),now()+interval '5 minutes',repeat('f',64));
 perform set_config('test.quote99_cancel',j->>'quoteId',true);
end $test$;
reset role;
set local role authenticated;
do $test$ declare q uuid:=current_setting('test.quote99_cancel')::uuid;j jsonb;begin
 perform public.pitacco_owner_99entrega_reserve(q,900,true);
 j:=public.pitacco_owner_99entrega_send_authorize(q,900,true);
 perform set_config('test.reserve99_cancel',j->>'reservation_id',true);
end $test$;
reset role;
set local role service_role;
do $test$ declare r uuid:=current_setting('test.reserve99_cancel')::uuid;begin
 perform public.pitacco_99entrega_dispatch_begin(r);
 perform public.pitacco_99entrega_dispatch_finish(r,'fixture-portal-cancel');
end $test$;
reset role;
-- Cancellation remains possible after the quote has expired.
update pitacco_private.integration_dispatch_test_quote set expires_at=now()-interval '1 second' where id=current_setting('test.quote99_cancel')::uuid;
set local role authenticated;
do $test$ declare q uuid:=current_setting('test.quote99_cancel')::uuid;j jsonb;begin
 begin perform public.pitacco_owner_99entrega_cancel_authorize(q,true,false,false);raise exception 'custody missing';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_owner_99entrega_cancel_authorize(q,true,true,false);
 perform set_config('test.intent99_cancel',j->>'intent_id',true);
 assert j->>'authorized'='true';
end $test$;
reset role;
set local role service_role;
do $test$ declare i uuid:=current_setting('test.intent99_cancel')::uuid;j jsonb;x jsonb;p uuid;begin
 j:=public.pitacco_99entrega_test_cancel_context(i);
 x:=jsonb_build_object('accountId',j->>'accountId','externalOrderId',j->>'externalOrderId','orderId',j->>'orderId','revision',j->'revision','status','waiting','replacementId',null);
 p:=(public.pitacco_99entrega_test_cancel_begin(i,x)->>'permitId')::uuid;
 assert public.pitacco_99entrega_test_cancel_finish(i,p,'uncertain')->>'allowNewDispatch'='false';
end $test$;
reset role;
set local role authenticated;
do $test$ declare q uuid:=current_setting('test.quote99_cancel')::uuid;begin
 begin perform public.pitacco_owner_99entrega_cancel_authorize(q,true,true,false);raise exception 'cancel replay';exception when object_not_in_prerequisite_state then null;end;
 assert public.pitacco_owner_99entrega_cancel_authorize(q,false,false,true)->>'reconcile'='true';
end $test$;
reset role;
update pitacco_private.integration_credential_vault set revoked_at=now() where provider='99entrega' and store_id is null and revision=1;
set local role service_role;
do $test$ begin
 assert public.pitacco_99entrega_bound_sandbox_credential('f9200000-0000-0000-0000-000000000001',1) is null;
end $test$;
reset role;
rollback;
