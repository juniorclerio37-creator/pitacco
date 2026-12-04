begin;
insert into auth.users(id,email,email_confirmed_at) values ('f7100000-0000-0000-0000-000000000001','inbox-owner@example.invalid',now()),('f7100000-0000-0000-0000-000000000002','inbox-other@example.invalid',now());
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('f7100000-0000-0000-0000-000000000001',sha256(convert_to('inbox-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
insert into pitacco_private.integration_webhook_account(id,provider,environment,account_reference,signature_encoding,verified_at,enabled) values
 ('f7200000-0000-0000-0000-000000000001','99entrega','sandbox','fixture-account-a','base64',now(),true),
 ('f7200000-0000-0000-0000-000000000002','99entrega','sandbox','fixture-account-b','base64',now(),true),
 ('f7200000-0000-0000-0000-000000000003','99entrega','production','fixture-account-c','base64',now(),true),
 ('f7200000-0000-0000-0000-000000000004','99entrega','sandbox','fixture-account-d','base64',null,false);
set local role service_role;
do $test$ declare a uuid:='f7200000-0000-0000-0000-000000000001'; b uuid:='f7200000-0000-0000-0000-000000000002'; t bigint:=floor(extract(epoch from now())); j jsonb;begin
 j:=public.pitacco_99entrega_inbox_record(a,'same-event','DriverAccepted',t,'order-a',null,null);
 assert j->>'duplicate'='false' and j->>'state'='pending_reconciliation';
 assert public.pitacco_99entrega_inbox_record(a,'same-event','DriverAccepted',t,'order-a',null,null)->>'duplicate'='true';
 assert public.pitacco_99entrega_inbox_record(b,'same-event','DriverAccepted',t,'order-b',null,null)->>'duplicate'='false';
 begin perform public.pitacco_99entrega_inbox_record(a,'same-event','OrderCompleted',t,'order-a',null,null);raise exception 'conflicting duplicate accepted';exception when unique_violation then null;end;
 begin perform public.pitacco_99entrega_inbox_record(a,'stale','DriverAccepted',t-86401,'order-a',null,null);raise exception 'stale event accepted';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_99entrega_inbox_record('f7200000-0000-0000-0000-000000000003','production','DriverAccepted',t,'order-a',null,null);raise exception 'production event accepted';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_99entrega_inbox_record('f7200000-0000-0000-0000-000000000004','disabled','DriverAccepted',t,'order-a',null,null);raise exception 'unverified account accepted';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','f7100000-0000-0000-0000-000000000002',true);
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
do $test$ begin
 begin perform public.pitacco_99entrega_inbox_diagnostics();raise exception 'nonowner diagnostics accepted';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f7100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal1"}',true);
do $test$ begin
 begin perform public.pitacco_99entrega_inbox_diagnostics();raise exception 'MFA bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
do $test$ declare j jsonb;begin
 j:=public.pitacco_99entrega_inbox_diagnostics();
 assert j->>'verified_accounts'='2' and j->>'pending'='2' and j->>'received_24h'='2';
 assert jsonb_array_length(j->'recent')=2;
 assert not (j::text like '%order-a%' or j::text like '%same-event%' or j::text like '%fixture-account%');
 begin perform public.pitacco_99entrega_inbox_record('f7200000-0000-0000-0000-000000000001','direct','DriverAccepted',floor(extract(epoch from now()))::bigint,'order-a',null,null);raise exception 'browser write allowed';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert (select count(*) from pitacco_private.integration_webhook_inbox)=2;
 assert not has_table_privilege('authenticated','pitacco_private.integration_webhook_inbox','select');
 assert not has_function_privilege('anon','public.pitacco_99entrega_inbox_diagnostics()','execute');
end $test$;
rollback;
