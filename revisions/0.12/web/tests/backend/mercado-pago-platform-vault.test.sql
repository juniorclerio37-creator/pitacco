begin;
insert into auth.users(id,email,email_confirmed_at) values ('fc200000-0000-0000-0000-000000000001','mp-vault-owner@example.invalid',now()),('fc200000-0000-0000-0000-000000000002','mp-vault-other@example.invalid',now());
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('fc200000-0000-0000-0000-000000000001',sha256(convert_to('mp-vault-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
set local role authenticated;
select set_config('request.jwt.claim.sub','fc200000-0000-0000-0000-000000000002',true);
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
do $test$ begin
 begin perform public.pitacco_mercado_pago_vault_status('sandbox');raise exception 'nonowner read allowed';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_mercado_pago_vault_claim('sandbox',0);raise exception 'nonowner claim allowed';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','fc200000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal1"}',true);
do $test$ begin
 begin perform public.pitacco_mercado_pago_vault_claim('sandbox',0);raise exception 'MFA bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
do $test$ declare j jsonb;begin
 assert public.pitacco_mercado_pago_vault_status('sandbox')->>'configured'='false';
 j:=public.pitacco_mercado_pago_vault_claim('sandbox',0);
 assert j->>'revision'='1' and j->>'environment'='sandbox';
 perform set_config('test.mp_claim',j->>'claim',true);
 begin perform public.pitacco_mercado_pago_vault_claim('production',0);raise exception 'rate limit bypass';exception when object_not_in_prerequisite_state then null;end;
 begin perform public.pitacco_mercado_pago_vault_commit((j->>'claim')::uuid,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'browser commit allowed';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare c uuid:=current_setting('test.mp_claim')::uuid;begin
 assert public.pitacco_mercado_pago_vault_commit(c,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'environment'='sandbox';
 begin perform public.pitacco_mercado_pago_vault_commit(c,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'claim replay allowed';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role authenticated;
do $test$ begin
 assert public.pitacco_mercado_pago_vault_status('sandbox')->>'configured'='true';
 assert public.pitacco_mercado_pago_vault_status('production')->>'configured'='false';
 assert public.pitacco_mercado_pago_vault_status('sandbox')->>'homologated'='false';
end $test$;
reset role;
do $test$ begin
 assert not has_table_privilege('authenticated','pitacco_private.integration_credential_vault','select');
 assert not has_function_privilege('authenticated','public.pitacco_mercado_pago_vault_commit(uuid,text,text,text)','execute');
 assert not exists(select 1 from pitacco_private.integration_provider_release where provider='mercado-pago' and platform_enabled);
end $test$;
rollback;
