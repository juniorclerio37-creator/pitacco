-- Windows return blocks new Android claims, not jobs already owned.
begin;
insert into auth.users(id,email) values ('f3100000-0000-0000-0000-000000000001','print-priority@example.invalid');
insert into public.stores(id,name) values ('f3200000-0000-0000-0000-000000000001','Print priority fixture');
insert into public.store_members(store_id,user_id,role) values ('f3200000-0000-0000-0000-000000000001','f3100000-0000-0000-0000-000000000001','gestor');
insert into public.print_sectors(store_id,sector,printer,width,copies,enabled) values
 ('f3200000-0000-0000-0000-000000000001','balcao','Principal',80,1,true),
 ('f3200000-0000-0000-0000-000000000001','pitacco_cozinha','Cozinha',58,1,true);
insert into pitacco_private.android_print_pilot(store_id,enabled) values ('f3200000-0000-0000-0000-000000000001',true);
set local role authenticated;
select set_config('request.jwt.claim.sub','f3100000-0000-0000-0000-000000000001',true);
do $test$
begin
 assert public.pitacco_bind_android_print_device('f3200000-0000-0000-0000-000000000001','f3300000-0000-0000-0000-000000000002')='bound';
 assert public.pitacco_windows_connection('f3200000-0000-0000-0000-000000000001')->>'print_device_platform'='android';
end $test$;
reset role;
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt,accepted_at)
 values ('f3400000-0000-0000-0000-000000000001','f3200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','preparing','{}',now());
-- Explicit independent test jobs ensure time windows and automatic sector
-- configuration do not obscure the device priority assertion.
insert into public.print_jobs(id,store_id,order_id,sector,printer,width,copy_no,request_id,receipt,receipt_text,state,device_id) values
 ('f3500000-0000-0000-0000-000000000001','f3200000-0000-0000-0000-000000000001','f3400000-0000-0000-0000-000000000001','balcao','Principal',80,1,'f3600000-0000-0000-0000-000000000001','{}','Fixture','saved','f3300000-0000-0000-0000-000000000002'),
 ('f3500000-0000-0000-0000-000000000002','f3200000-0000-0000-0000-000000000001','f3400000-0000-0000-0000-000000000001','pitacco_cozinha','Cozinha',58,1,'f3600000-0000-0000-0000-000000000002','{}','Fixture','pending',null);
set local role authenticated;
do $test$
declare s uuid:='f3200000-0000-0000-0000-000000000001'; a uuid:='f3300000-0000-0000-0000-000000000002'; w uuid:='f3300000-0000-0000-0000-000000000001'; j1 uuid:='f3500000-0000-0000-0000-000000000001'; j2 uuid:='f3500000-0000-0000-0000-000000000002'; returned_jobs jsonb; order_id_value uuid:='f3400000-0000-0000-0000-000000000001';
begin
 assert (select status='accepted' from public.orders where id=order_id_value and store_id=s),'Manager can see accepted order while Android owns printing';
 perform public.pitacco_windows_ping(s,w);
 assert public.pitacco_windows_connection(s)->>'status'='connected';
 assert (select count(*)=1 and bool_and(id=j1) from public.claim_print_jobs(s,a)), 'Returning Windows must stop new Android claims';
 assert public.pitacco_android_begin_print(s,a,j1);
 assert not public.pitacco_android_begin_print(s,a,j1);
 begin perform public.pitacco_switch_print_device(s,w);raise exception 'Unsafe transfer' using errcode='P0002';exception when raise_exception then null;end;
 perform public.ack_print_job(j1,a,'submitted',null);
 assert public.pitacco_switch_print_device(s,w)='switched';
 assert public.pitacco_windows_connection(s)->>'print_device_platform'='windows';
 -- The accepted order can also have automatic sector jobs created by
 -- existing triggers. Validate our explicit kitchen job and exclude the
 -- already submitted Android job without assuming the total queue size.
 assert (select status='accepted' from public.orders where id=order_id_value and store_id=s),'Order visibility must be independent of print ownership';
 select coalesce(jsonb_agg(jsonb_build_object('id',q.id,'state',q.state,'device',q.device_id,'sector',q.sector)),'[]'::jsonb) into returned_jobs from public.claim_print_jobs(s,w) q;
 assert not exists(select 1 from jsonb_array_elements(returned_jobs) v where v->>'id'=j1::text),'Submitted Android job returned to Windows';
 assert exists(select 1 from jsonb_array_elements(returned_jobs) v where v->>'id'=j2::text and v->>'device'=w::text and v->>'state'='claimed'), 'Windows kitchen claim missing; returned='||returned_jobs::text;
 assert (select status='accepted' from public.orders where id=order_id_value and store_id=s),'Print claim must not modify order status';
 begin perform public.claim_print_jobs(s,a);raise exception 'Old Android still authorized' using errcode='P0002';exception when raise_exception then null;end;
end $test$;
reset role;
do $test$
begin
 assert (select state='submitted' and device_id='f3300000-0000-0000-0000-000000000002' from public.print_jobs where id='f3500000-0000-0000-0000-000000000001');
 assert (select state='claimed' and device_id='f3300000-0000-0000-0000-000000000001' from public.print_jobs where id='f3500000-0000-0000-0000-000000000002');
end $test$;
rollback;
