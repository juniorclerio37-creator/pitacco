begin;
insert into auth.users(id,email,email_confirmed_at) values ('f6100000-0000-0000-0000-000000000001','vault-owner@example.invalid',now()),('f6100000-0000-0000-0000-000000000002','vault-other@example.invalid',now());
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('f6100000-0000-0000-0000-000000000001',sha256(convert_to('vault-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
set local role authenticated;
select set_config('request.jwt.claim.sub','f6100000-0000-0000-0000-000000000002',true);
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
do $test$ begin
 begin perform public.pitacco_99entrega_vault_claim(0);raise exception 'nonowner claim allowed';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f6100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal1"}',true);
do $test$ begin
 begin perform public.pitacco_99entrega_vault_claim(0);raise exception 'MFA bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
do $test$ declare j jsonb; begin
 assert public.pitacco_99entrega_vault_status()->>'configured'='false';
 j:=public.pitacco_99entrega_vault_claim(0);
 perform set_config('test.vault_claim',j->>'claim',true);
 assert j->>'revision'='1';
 begin perform public.pitacco_99entrega_vault_claim(0);raise exception 'rate limit bypass';exception when object_not_in_prerequisite_state then null;end;
 begin perform public.pitacco_99entrega_vault_commit((j->>'claim')::uuid,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'browser commit allowed';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare c uuid:=current_setting('test.vault_claim')::uuid; begin
 assert public.pitacco_99entrega_vault_commit(c,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'revision'='1';
 begin perform public.pitacco_99entrega_vault_commit(c,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'claim replay allowed';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert not has_table_privilege('authenticated','pitacco_private.integration_credential_vault','select');
 assert not has_function_privilege('authenticated','public.pitacco_99entrega_vault_commit(uuid,text,text,text)','execute');
 assert (select count(*) from pitacco_private.integration_vault_audit)=1;
 assert not exists(select 1 from pitacco_private.integration_provider_release where provider='99entrega' and platform_enabled);
end $test$;
rollback;
