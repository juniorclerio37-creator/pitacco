begin;
insert into public.stores(id,name) values('fd820000-0000-0000-0000-000000000001','Commercial Pix fixture'),('fd820000-0000-0000-0000-000000000002','Other fixture');
insert into pitacco_private.integration_credential_vault(provider,environment,revision,key_id,iv,ciphertext) values('mercado-pago','production',1,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('mercado-pago','production','fd820000-0000-0000-0000-000000000001',1,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
insert into pitacco_private.mp_production_oauth_connection(store_id,merchant_user_id,platform_revision,credential_revision,expires_at) values('fd820000-0000-0000-0000-000000000001','456',1,1,now()+interval '30 days');
do $test$
declare s uuid:='fd820000-0000-0000-0000-000000000001'; q uuid:='fd830000-0000-0000-0000-000000000001'; a uuid;
begin
 assert not has_table_privilege('authenticated','pitacco_private.mp_commercial_pix_intent','select');
 assert not has_function_privilege('anon','pitacco_private.mp_commercial_pix_reserve(uuid,uuid,integer,text)','execute');
 assert not has_function_privilege('authenticated','pitacco_private.mp_commercial_pix_record(uuid,uuid,text,integer,text,text,timestamptz)','execute');
 assert not has_function_privilege('service_role','pitacco_private.mp_commercial_pix_claim(uuid)','execute');
 a:=pitacco_private.mp_commercial_pix_reserve(s,q,4255,repeat('a',64));
 assert a=pitacco_private.mp_commercial_pix_reserve(s,q,4255,repeat('a',64));
 begin perform pitacco_private.mp_commercial_pix_reserve(s,q,4256,repeat('a',64));raise exception 'changed amount';exception when invalid_parameter_value then null;end;
 begin perform pitacco_private.mp_commercial_pix_reserve(s,q,4255,repeat('b',64));raise exception 'changed payload';exception when invalid_parameter_value then null;end;
 assert pitacco_private.mp_commercial_pix_claim(a);
 assert not pitacco_private.mp_commercial_pix_claim(a);
 begin perform pitacco_private.mp_commercial_pix_record(a,s,'999',4255,'987','approved',now());raise exception 'wrong merchant';exception when insufficient_privilege then null;end;
 begin perform pitacco_private.mp_commercial_pix_record(a,s,'456',4256,'987','approved',now());raise exception 'wrong amount';exception when insufficient_privilege then null;end;
 assert pitacco_private.mp_commercial_pix_record(a,s,'456',4255,'987','pending',now()-interval '1 minute')='pending';
 assert pitacco_private.mp_commercial_pix_record(a,s,'456',4255,'987','approved',now())='approved';
 assert pitacco_private.mp_commercial_pix_record(a,s,'456',4255,'987','pending',now()+interval '1 second')='approved';
 begin perform pitacco_private.mp_commercial_pix_record(a,s,'456',4255,'988','approved',now());raise exception 'replaced payment';exception when insufficient_privilege then null;end;
 assert pitacco_private.mp_commercial_pix_record(a,s,'456',4255,'987','approved',now())='approved';
 assert (select count(*) from pitacco_private.mp_commercial_pix_intent where checkout_id=q)=1;
 assert not exists(select 1 from public.orders where store_id=s);
end $test$;
rollback;
