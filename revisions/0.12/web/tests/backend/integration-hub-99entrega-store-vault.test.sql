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
 perform set_config('test.99_store_claim',j->>'claim',true);
end $test$;
reset role;
set local role service_role;
do $test$ declare j jsonb;begin
 j:=public.pitacco_99entrega_vault_commit(current_setting('test.99_store_claim')::uuid,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
 assert j->>'store_id'='ad200000-0000-0000-0000-000000000001';
end $test$;
reset role;
do $test$ begin
 assert not exists(select 1 from pitacco_private.integration_credential_vault where provider='99entrega' and store_id is null);
 assert not exists(select 1 from pitacco_private.integration_credential_vault where provider='99entrega' and store_id='ad200000-0000-0000-0000-000000000002');
 assert exists(select 1 from pitacco_private.integration_vault_audit where store_id='ad200000-0000-0000-0000-000000000001');
end $test$;
update pitacco_private.integration_vault_claim set created_at=now()-interval '31 seconds' where id=current_setting('test.99_store_claim')::uuid;
set local role authenticated;
do $test$ declare s uuid:='ad200000-0000-0000-0000-000000000001';j jsonb;begin
 assert public.pitacco_99entrega_store_vault_status(s)->>'configured'='true';
 assert public.pitacco_99entrega_vault_status()->>'configured'='false';
 j:=public.pitacco_99entrega_store_vault_claim(s,1,'retest');
 perform set_config('test.99_store_retest',j->>'claim',true);
end $test$;
reset role;
set local role service_role;
do $test$ begin
 assert public.pitacco_99entrega_vault_retest_read(current_setting('test.99_store_retest')::uuid)->>'store_id'='ad200000-0000-0000-0000-000000000001';
end $test$;
reset role;
rollback;
