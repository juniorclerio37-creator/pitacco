begin;
insert into public.stores(id,name) values ('ad200000-0000-0000-0000-000000000001','Webhook A'),('ad200000-0000-0000-0000-000000000002','Webhook B');
insert into pitacco_private.integration_lalamove_merchant_setup(store_id,environment,account_fingerprint,receiver_id,credential_revision,city_count,receiver_enabled) values
 ('ad200000-0000-0000-0000-000000000001','sandbox',repeat('a',64),'ad100000-0000-0000-0000-000000000001',1,1,true),
 ('ad200000-0000-0000-0000-000000000002','sandbox',repeat('b',64),'ad100000-0000-0000-0000-000000000002',1,1,false);
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values
 ('lalamove','sandbox','ad200000-0000-0000-0000-000000000001',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA'),
 ('lalamove','sandbox','ad200000-0000-0000-0000-000000000002',1,'test-v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
set local role service_role;
do $test$ declare a uuid:='ad100000-0000-0000-0000-000000000001';b uuid:='ad100000-0000-0000-0000-000000000002';j jsonb;begin
 j:=public.pitacco_lalamove_merchant_receiver_context(a,'sandbox');
 assert j->>'store_id'='ad200000-0000-0000-0000-000000000001';
 assert public.pitacco_lalamove_merchant_receiver_context(a,'production') is null;
 assert public.pitacco_lalamove_merchant_receiver_context(b,'sandbox') is null;
 j:=public.pitacco_lalamove_merchant_inbox_record(a,'sandbox',1,repeat('c',64),'123',null,'ON_GOING',now());
 assert j->>'recorded'='true' and j->>'duplicate'='false';
 j:=public.pitacco_lalamove_merchant_inbox_record(a,'sandbox',1,repeat('c',64),'123',null,'ON_GOING',now());
 assert j->>'duplicate'='true';
 begin perform public.pitacco_lalamove_merchant_inbox_record(b,'sandbox',1,repeat('c',64),'123',null,'ON_GOING',now());raise exception 'disabled receiver accepted';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_lalamove_merchant_inbox_record(a,'sandbox',2,repeat('d',64),'123',null,'ON_GOING',now());raise exception 'wrong revision accepted';exception when insufficient_privilege then null;end;
end $test$;
reset role;
update pitacco_private.integration_credential_vault set revoked_at=now() where store_id='ad200000-0000-0000-0000-000000000001' and provider='lalamove';
set local role service_role;
do $test$ begin
 assert public.pitacco_lalamove_merchant_receiver_context('ad100000-0000-0000-0000-000000000001','sandbox') is null;
end $test$;
reset role;
do $test$ begin
 assert (select count(*) from pitacco_private.integration_lalamove_merchant_inbox where receiver_id='ad100000-0000-0000-0000-000000000001')=1;
 assert not has_table_privilege('authenticated','pitacco_private.integration_lalamove_merchant_inbox','select');
 assert not has_function_privilege('authenticated','public.pitacco_lalamove_merchant_receiver_context(uuid,text)','execute');
end $test$;
rollback;
