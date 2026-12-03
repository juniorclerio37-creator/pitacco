begin;
insert into pitacco_private.integration_webhook_account(id,provider,environment,account_reference,signature_encoding,verified_at,enabled) values
 ('f8200000-0000-0000-0000-000000000001','99entrega','sandbox','queue-fixture','base64',now(),true),
 ('f8200000-0000-0000-0000-000000000002','99entrega','production','queue-production','base64',now(),true);
insert into pitacco_private.integration_99entrega_test_delivery(account_id,external_reference,provider_reference,environment_verified,status) values
 ('f8200000-0000-0000-0000-000000000001','fixture-external','fixture-provider',true,'waiting');
select public.pitacco_99entrega_inbox_record('f8200000-0000-0000-0000-000000000001','fixture-event','OrderCompleted',floor(extract(epoch from now()))::bigint,'fixture-provider',null,'fixture-external');
set local role service_role;
do $test$ declare a uuid:='f8200000-0000-0000-0000-000000000001'; j jsonb; l uuid;begin
 j:=public.pitacco_99entrega_reconciliation_claim(a); l:=(j->>'lease')::uuid;
 assert j->'binding'->>'status'='waiting';
 assert public.pitacco_99entrega_reconciliation_claim(a) is null;
 assert public.pitacco_99entrega_reconciliation_finish(l,'retry',null,'provider_unavailable')->>'state'='pending_reconciliation';
 assert public.pitacco_99entrega_reconciliation_claim(a) is null;
 begin perform public.pitacco_99entrega_reconciliation_finish(l,'reconciled','completed',null);raise exception 'old lease accepted';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_99entrega_reconciliation_claim('f8200000-0000-0000-0000-000000000002');raise exception 'production allowed';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update pitacco_private.integration_webhook_inbox set retry_at=now() where account_id='f8200000-0000-0000-0000-000000000001';
set local role service_role;
do $test$ declare a uuid:='f8200000-0000-0000-0000-000000000001'; j jsonb;begin
 j:=public.pitacco_99entrega_reconciliation_claim(a);
 assert public.pitacco_99entrega_reconciliation_finish((j->>'lease')::uuid,'reconciled','delivering',null)->>'state'='reconciled';
 assert public.pitacco_99entrega_reconciliation_claim(a) is null;
end $test$;
reset role;
do $test$ begin
 assert (select status from pitacco_private.integration_99entrega_test_delivery where account_id='f8200000-0000-0000-0000-000000000001')='delivering';
 assert not has_function_privilege('authenticated','public.pitacco_99entrega_reconciliation_claim(uuid)','execute');
 assert not has_function_privilege('anon','public.pitacco_99entrega_reconciliation_finish(uuid,text,text,text)','execute');
end $test$;
rollback;
