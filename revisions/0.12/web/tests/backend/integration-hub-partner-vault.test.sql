begin;
insert into auth.users(id,email,email_confirmed_at) values ('fc100000-0000-0000-0000-000000000001','partner-vault-owner@example.invalid',now()),('fc100000-0000-0000-0000-000000000002','partner-vault-other@example.invalid',now());
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('fc100000-0000-0000-0000-000000000001',sha256(convert_to('partner-vault-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
set local role authenticated;
select set_config('request.jwt.claim.sub','fc100000-0000-0000-0000-000000000002',true);
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
do $test$ begin
 begin perform public.pitacco_partner_vault_status('ifood-shipping');raise exception 'shipping nonowner read';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_partner_vault_status('uber-direct');raise exception 'nonowner read';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_partner_vault_claim('lalamove',0,'save');raise exception 'nonowner claim';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','fc100000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"aal":"aal1"}',true);
do $test$ begin
 begin perform public.pitacco_partner_vault_claim('ifood-shipping',0,'save');raise exception 'shipping MFA bypass';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_partner_vault_claim('uber-direct',0,'save');raise exception 'MFA bypass';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claims','{"aal":"aal2"}',true);
do $test$ declare u jsonb;l jsonb;i jsonb;begin
 assert public.pitacco_partner_vault_status('uber-direct')->>'configured'='false';
 u:=public.pitacco_partner_vault_claim('uber-direct',0,'save');
 l:=public.pitacco_partner_vault_claim('lalamove',0,'save');
 i:=public.pitacco_partner_vault_claim('ifood-shipping',0,'save');
 perform set_config('test.partner_ifood_claim',i->>'claim',true);
 perform set_config('test.partner_uber_claim',u->>'claim',true);
 perform set_config('test.partner_lala_claim',l->>'claim',true);
 assert u->>'revision'='1' and l->>'revision'='1';
 begin perform public.pitacco_partner_vault_commit((u->>'claim')::uuid,'uber-direct','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'browser commit';exception when insufficient_privilege then null;end;
end $test$;
reset role;
set local role service_role;
do $test$ declare u uuid:=current_setting('test.partner_uber_claim')::uuid;l uuid:=current_setting('test.partner_lala_claim')::uuid;begin
 begin perform public.pitacco_partner_vault_commit(u,'ifood-shipping','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'cross provider shipping claim';exception when insufficient_privilege then null;end;
 assert public.pitacco_partner_vault_commit(current_setting('test.partner_ifood_claim')::uuid,'ifood-shipping','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'environment_verified'='false';
 begin perform public.pitacco_partner_vault_commit(u,'lalamove','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'cross provider claim';exception when insufficient_privilege then null;end;
 assert public.pitacco_partner_vault_commit(u,'uber-direct','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'environment_verified'='false';
 assert public.pitacco_partner_vault_commit(l,'lalamove','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'environment_verified'='true';
 begin perform public.pitacco_partner_vault_commit(u,'uber-direct','v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');raise exception 'claim replay';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update pitacco_private.integration_partner_vault_claim set created_at=now()-interval '31 seconds';
set local role authenticated;
do $test$ declare j jsonb;begin
 assert public.pitacco_partner_vault_status('ifood-shipping')->>'configured'='true';
 assert public.pitacco_partner_vault_status('ifood-shipping')->>'homologated'='false';
 assert public.pitacco_partner_vault_status('uber-direct')->>'homologated'='false';
 j:=public.pitacco_partner_vault_claim('uber-direct',1,'retest');
 perform set_config('test.partner_retest',j->>'claim',true);
end $test$;
reset role;
set local role service_role;
do $test$ declare c uuid:=current_setting('test.partner_retest')::uuid;begin
 assert public.pitacco_partner_vault_retest_read(c,'uber-direct')->>'revision'='1';
 begin perform public.pitacco_partner_vault_retest_read(c,'uber-direct');raise exception 'retest replay';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert not has_table_privilege('authenticated','pitacco_private.integration_credential_vault','select');
 assert not exists(select 1 from pitacco_private.integration_provider_release where provider in ('uber-direct','lalamove','ifood-shipping') and platform_enabled);
end $test$;
rollback;
