begin;
insert into pitacco_private.integration_webhook_account(id,provider,environment,account_reference,signature_encoding,verified_at,enabled) values
 ('f9200000-0000-0000-0000-000000000001','99entrega','sandbox','dispatch-fixture','base64',now(),true);
insert into pitacco_private.integration_dispatch_test_quote(id,account_id,test_order_id,provider,external_reference,estimate_reference,fee_cents,expires_at,request_fingerprint) values
 ('f9300000-0000-0000-0000-000000000001','f9200000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000001','99entrega','fixture-ext-1','estimate-1',800,now()+interval '10 minutes',repeat('a',64)),
 ('f9300000-0000-0000-0000-000000000002','f9200000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000001','99entrega','fixture-ext-1','estimate-2',900,now()+interval '10 minutes',repeat('b',64)),
 ('f9300000-0000-0000-0000-000000000003','f9200000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000002','99entrega','fixture-ext-2','estimate-3',800,now()-interval '1 minute',repeat('c',64));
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
rollback;
