begin;
insert into public.stores(id,name) values('fc820000-0000-0000-0000-000000000001','Paid checkout fixture');
insert into auth.users(id,email,email_confirmed_at) values('fc810000-0000-0000-0000-000000000001','paid-checkout-fixture@example.invalid',now());
insert into public.store_members(store_id,user_id,role) values('fc820000-0000-0000-0000-000000000001','fc810000-0000-0000-0000-000000000001','gestor');
select set_config('request.jwt.claim.sub','fc810000-0000-0000-0000-000000000001',true);
select set_config('request.jwt.claims','{"sub":"fc810000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select public.pitacco_merchant_confirm_plan_change('fc820000-0000-0000-0000-000000000001','free','2026-11-24-v4');
select set_config('request.jwt.claim.sub','',true);
select set_config('request.jwt.claims','{"role":"anon"}',true);

insert into pitacco_private.integration_credential_vault(provider,environment,revision,key_id,iv,ciphertext) values('mercado-pago','production',1,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('mercado-pago','production','fc820000-0000-0000-0000-000000000001',1,'v1','AAAAAAAAAAAAAAAA','AAAAAAAAAAAAAAAAAAAAAAAA');
insert into pitacco_private.mp_production_oauth_connection(store_id,merchant_user_id,platform_revision,credential_revision,expires_at) values('fc820000-0000-0000-0000-000000000001','456',1,1,now()+interval '30 days');
do $test$
declare s uuid:='fc820000-0000-0000-0000-000000000001';
 q uuid:='fc830000-0000-0000-0000-000000000001';
 a uuid; o uuid; d text; receipt jsonb:='{"payment":"pix_mercado_pago","payment_status":"pending","customer":"Cliente","items":[],"logistics":"retirada","total":42.55}';
begin
 assert not has_function_privilege('authenticated','pitacco_private.mp_commercial_order_gate()','execute');
 begin
  insert into public.orders(store_id,channel,gross,source,status,request_id,receipt) values(s,'Delivery próprio',42.55,'proprio','pending',q,receipt);
  raise exception 'unpaid order inserted';
 exception when sqlstate 'PMP01' then
  get stacked diagnostics d=PG_EXCEPTION_DETAIL;
 end;
 assert (d::jsonb->>'amount_cents')::int=4255;
 a:=pitacco_private.mp_commercial_pix_reserve(s,q,4255,d::jsonb->>'checkout_fingerprint');
 assert pitacco_private.mp_commercial_pix_claim(a);
 perform pitacco_private.mp_commercial_pix_record(a,s,'456',4255,'987','pending',now()-interval '1 minute');
 begin
  insert into public.orders(store_id,channel,gross,source,status,request_id,receipt) values(s,'Delivery próprio',42.55,'proprio','pending',q,receipt);
  raise exception 'pending payment inserted';
 exception when insufficient_privilege then null;end;
 assert not exists(select 1 from public.orders where store_id=s);
 perform pitacco_private.mp_commercial_pix_record(a,s,'456',4255,'987','approved',now());
 begin
  insert into public.orders(store_id,channel,gross,source,status,request_id,receipt) values(s,'Delivery próprio',42.55,'proprio','pending',q,receipt||'{"customer":"Outra pessoa"}'::jsonb);
  raise exception 'modified checkout inserted';
 exception when invalid_parameter_value then null;end;
 insert into public.orders(store_id,channel,gross,source,status,request_id,receipt) values(s,'Delivery próprio',42.55,'proprio','pending',q,receipt) returning id into o;
 assert (select i.order_id=o from pitacco_private.mp_commercial_pix_intent i where id=a);
 assert (select r.receipt->>'payment_status'='paid' and r.receipt->>'mp_payment_id'='987' and (r.receipt->>'amount_to_collect')::numeric=0 from public.orders r where id=o);
 begin
  insert into public.orders(store_id,channel,gross,source,status,request_id,receipt) values(s,'Delivery próprio',42.55,'proprio','pending',q,receipt);
  raise exception 'payment used twice';
 exception when insufficient_privilege then null;end;
 begin update public.orders set gross=43 where id=o;raise exception 'changed paid total';exception when insufficient_privilege then null;end;
 assert (select count(*) from public.orders where store_id=s)=1;
end $test$;
set constraints all immediate;
rollback;
