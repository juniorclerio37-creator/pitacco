begin;
insert into auth.users(id,email) values ('f3100000-0000-0000-0000-000000000001','merchant-push@example.invalid');
insert into public.stores(id,name) values ('f3200000-0000-0000-0000-000000000001','Merchant push A'),('f3200000-0000-0000-0000-000000000002','Merchant push B');
insert into public.store_members(store_id,user_id,role) values ('f3200000-0000-0000-0000-000000000001','f3100000-0000-0000-0000-000000000001','gestor');
set local role authenticated;
select set_config('request.jwt.claim.sub','f3100000-0000-0000-0000-000000000001',true);
do $test$
begin
 begin
 perform public.pitacco_register_merchant_push('f3200000-0000-0000-0000-000000000001','f3300000-0000-0000-0000-000000000001',repeat('a',60));
 raise exception 'fixture: registered while disabled' using errcode='P0002';
 exception when raise_exception then null;end;
 assert not has_function_privilege('authenticated','public.pitacco_claim_merchant_push()','EXECUTE');
 assert not has_schema_privilege('authenticated','pitacco_private','USAGE');
end $test$;
reset role;
update pitacco_private.merchant_push_settings set enabled=true;
set local role authenticated;
do $test$
declare s uuid:='f3200000-0000-0000-0000-000000000001'; d uuid:='f3300000-0000-0000-0000-000000000001'; a jsonb;b jsonb;
begin
 a:=public.pitacco_register_merchant_push(s,d,repeat('a',60));
 b:=public.pitacco_register_merchant_push(s,d,repeat('a',60));
 assert a->>'registration_id'=b->>'registration_id','renewal stable';
 begin
 perform public.pitacco_register_merchant_push('f3200000-0000-0000-0000-000000000002',d,repeat('a',60));
 raise exception 'fixture: cross store';
 exception when insufficient_privilege then null;end;
end $test$;
reset role;
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt,accepted_at)
values('f3400000-0000-0000-0000-000000000001','f3200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','preparing','{}',now());
set local role service_role;
do $test$
declare event record;
begin
 select * into strict event from public.pitacco_claim_merchant_push();
 assert event.token=repeat('a',60);
 assert event.order_id='f3400000-0000-0000-0000-000000000001';
 assert not exists(select 1 from public.pitacco_claim_merchant_push()),'no immediate repeat';
 perform public.pitacco_finish_merchant_push(event.event_id,event.token,'sent');
end $test$;
reset role;
do $test$
begin
 assert (select count(*) from pitacco_private.merchant_push_outbox where finished_at is not null)=1;
 assert not has_table_privilege('authenticated','pitacco_private.merchant_push_devices','SELECT');
 assert not has_function_privilege('anon','public.pitacco_register_merchant_push(uuid,uuid,text)','EXECUTE');
end $test$;
rollback;
