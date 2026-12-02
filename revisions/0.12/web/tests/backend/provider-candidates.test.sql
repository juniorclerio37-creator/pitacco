begin;
do $test$
declare owner_id uuid:=gen_random_uuid(); other_id uuid:=gen_random_uuid(); result jsonb; creds jsonb:=jsonb_build_object('api_key',repeat('K',40),'webhook_token',repeat('W',40));
begin
 insert into auth.users(id,email,email_confirmed_at) values(owner_id,owner_id::text||'@example.invalid',now()),(other_id,other_id::text||'@example.invalid',now());
 insert into pitacco_private.platform_owner(user_id,login_name_hash) values(owner_id,sha256(convert_to(owner_id::text,'UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
 assert not has_function_privilege('anon','public.pitacco_provider_candidate_save(text,jsonb)','execute');
 assert not has_function_privilege('authenticated','public.pitacco_provider_candidate_read(text)','execute');
 perform set_config('request.jwt.claim.sub',other_id::text,true);
 perform set_config('request.jwt.claims','{"aal":"aal2"}',true);
 begin perform public.pitacco_provider_candidate_save('asaas_production',creds);raise exception 'TEST unauthorized';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 perform set_config('request.jwt.claims','{"aal":"aal1"}',true);
 begin perform public.pitacco_provider_candidate_save('asaas_production',creds);raise exception 'TEST MFA bypass';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claims','{"aal":"aal2"}',true);
 result:=public.pitacco_provider_candidate_save('asaas_production',creds);
 assert result->>'active'='false' and not result ? 'credentials';
 assert public.pitacco_provider_candidate_read('asaas_production')->'credentials'=creds;
 assert public.pitacco_provider_candidate_read('asaas_sandbox') is null;
 assert public.pitacco_provider_candidate_status()::text not like '%'||repeat('K',40)||'%';
 assert public.pitacco_provider_candidate_read('pitacco_push_cron_secret') is null;
end $test$;
rollback;
