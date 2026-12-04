begin;
insert into auth.users(id,email,email_confirmed_at) values ('fd100000-0000-0000-0000-000000000001','partner-inbox-owner@example.invalid',now()),('fd100000-0000-0000-0000-000000000002','partner-inbox-other@example.invalid',now());
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('fd100000-0000-0000-0000-000000000001',sha256(convert_to('partner-inbox-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
insert into pitacco_private.integration_credential_vault(provider,environment,revision,key_id,iv,ciphertext) values('uber-direct','sandbox',1,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA'),('lalamove','sandbox',1,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
insert into pitacco_private.integration_partner_webhook_account(id,provider,credential_revision,account_reference,verified_at,enabled) values
 ('fd200000-0000-0000-0000-000000000001','uber-direct',1,'cus_fixture',now(),true),
 ('fd200000-0000-0000-0000-000000000002','lalamove',1,'fixture-account',now(),true);
set local role service_role;
do $test$ declare u uuid:='fd200000-0000-0000-0000-000000000001';l uuid:='fd200000-0000-0000-0000-000000000002';j jsonb;
begin
 j:=public.pitacco_partner_inbox_record(u,'uber-direct',1,'evt_fixture','del_fixture',null,'bat_fixture','pickup',now());
 assert j->>'duplicate'='false';
 assert public.pitacco_partner_inbox_record(u,'uber-direct',1,'evt_fixture','del_fixture',null,'bat_fixture','pickup',now())->>'duplicate'='true';
 begin perform public.pitacco_partner_inbox_record(u,'uber-direct',1,'evt_fixture','del_fixture',null,'bat_other','pickup',now());raise exception 'event collision allowed';exception when unique_violation then null;end;
 begin perform public.pitacco_partner_inbox_record(u,'lalamove',1,repeat('a',64),'123',null,null,'ON_GOING',now());raise exception 'provider mixup';exception when insufficient_privilege then null;end;
 assert public.pitacco_partner_inbox_record(l,'lalamove',1,repeat('a',64),'12345678901234567890','12345678901234567891',null,null,now())->>'recorded'='true';
 begin perform public.pitacco_partner_inbox_record(l,'lalamove',1,repeat('b',64),'123',null,null,null,now()-interval '25 hours');raise exception 'expired event';exception when invalid_parameter_value then null;end;
end $test$;
reset role;
update pitacco_private.integration_credential_vault set revoked_at=now() where provider='uber-direct' and revision=1;
set local role service_role;
do $test$ begin
 begin perform public.pitacco_partner_inbox_record('fd200000-0000-0000-0000-000000000001','uber-direct',1,'evt_new','del_fixture',null,null,'pickup',now());raise exception 'revoked key accepted';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','fd100000-0000-0000-0000-000000000002',true);
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
do $test$ begin
 begin perform public.pitacco_partner_inbox_diagnostics('uber-direct');raise exception 'nonowner diagnostics';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','fd100000-0000-0000-0000-000000000001',true);
do $test$ begin
 assert public.pitacco_partner_inbox_diagnostics('uber-direct')->>'verified_accounts'='0';
 assert public.pitacco_partner_inbox_diagnostics('lalamove')->>'verified_accounts'='1';
 assert public.pitacco_partner_inbox_diagnostics('lalamove')->>'pending'='1';
 assert not (public.pitacco_partner_inbox_diagnostics('lalamove')::text like '%12345678901234567890%');
end $test$;
reset role;
do $test$ begin
 assert not has_table_privilege('authenticated','pitacco_private.integration_partner_webhook_inbox','select');
 assert not has_function_privilege('authenticated','public.pitacco_partner_inbox_record(uuid,text,bigint,text,text,text,text,text,timestamptz)','execute');
end $test$;
rollback;
