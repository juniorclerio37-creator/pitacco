begin;
insert into public.stores(id,name) values('fe100000-0000-0000-0000-000000000001','Uber token fixture A'),('fe100000-0000-0000-0000-000000000002','Uber token fixture B');
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values
 ('uber-direct','sandbox','fe100000-0000-0000-0000-000000000001',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA'),
 ('uber-direct','sandbox','fe100000-0000-0000-0000-000000000002',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
set local role service_role;
do $test$ declare a uuid:='fe100000-0000-0000-0000-000000000001';b uuid:='fe100000-0000-0000-0000-000000000002';f text:=repeat('a',64);l uuid;j jsonb;e bigint:=floor(extract(epoch from clock_timestamp()+interval '30 days')*1000)::bigint;
begin
 j:=public.pitacco_uber_token_claim(a,'sandbox',1,f);
 assert j->>'state'='refresh';l:=(j->>'lease_id')::uuid;
 assert public.pitacco_uber_token_claim(a,'sandbox',1,f)->>'state'='busy';
 assert public.pitacco_uber_token_claim(b,'sandbox',1,f)->>'state'='cooldown';
 assert public.pitacco_uber_token_complete(a,'sandbox',1,f,gen_random_uuid(),e,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'committed'='false';
 assert public.pitacco_uber_token_complete(a,'sandbox',1,f,l,e,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA')->>'committed'='true';
 j:=public.pitacco_uber_token_claim(a,'sandbox',1,f);
 assert j->>'state'='cached' and j->>'token_id'=l::text;
 assert (j->>'expires_at')::bigint=e;
 assert public.pitacco_uber_token_invalidate(a,'sandbox',1,f,gen_random_uuid())->>'invalidated'='false';
 assert public.pitacco_uber_token_invalidate(a,'sandbox',1,f,l)->>'invalidated'='true';
 assert public.pitacco_uber_token_claim(a,'sandbox',1,f)->>'state'='cooldown';
 begin perform public.pitacco_uber_token_claim(a,'production',1,f);raise exception 'unbound environment allowed';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update pitacco_private.integration_uber_token_budget set next_allowed_at=clock_timestamp()-interval '1 second' where client_fingerprint=repeat('a',64);
set local role service_role;
do $test$ declare a uuid:='fe100000-0000-0000-0000-000000000001';b uuid:='fe100000-0000-0000-0000-000000000002';f text:=repeat('a',64);j jsonb;begin
 j:=public.pitacco_uber_token_claim(b,'sandbox',1,f);
 assert j->>'state'='refresh';
 assert public.pitacco_uber_token_complete(b,'sandbox',1,f,(j->>'lease_id')::uuid,null,null,null,null)->>'committed'='false';
 assert public.pitacco_uber_token_claim(b,'sandbox',1,f)->>'state'='cooldown';
 assert public.pitacco_uber_token_claim(a,'sandbox',1,f)->>'state'='cooldown';
end $test$;
reset role;
update pitacco_private.integration_credential_vault set revoked_at=now() where provider='uber-direct' and store_id='fe100000-0000-0000-0000-000000000001';
set local role service_role;
do $test$ begin
 begin perform public.pitacco_uber_token_claim('fe100000-0000-0000-0000-000000000001','sandbox',1,repeat('a',64));raise exception 'revoked credential accepted';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert not has_table_privilege('authenticated','pitacco_private.integration_uber_token_cache','select');
 assert not has_function_privilege('authenticated','public.pitacco_uber_token_claim(uuid,text,bigint,text)','execute');
 assert not has_function_privilege('anon','public.pitacco_uber_token_complete(uuid,text,bigint,text,uuid,bigint,text,text,text)','execute');
end $test$;
rollback;
