begin;
insert into auth.users(id,email) values ('f4100000-0000-0000-0000-000000000001','device-print-manager@example.invalid'),('f4100000-0000-0000-0000-000000000002','device-print-outsider@example.invalid');
insert into public.stores(id,name) values ('f4200000-0000-0000-0000-000000000001','Device print fixture');
insert into public.store_members(store_id,user_id,role) values ('f4200000-0000-0000-0000-000000000001','f4100000-0000-0000-0000-000000000001','gestor');
insert into public.print_sectors(store_id,sector,printer,width,copies,enabled) values ('f4200000-0000-0000-0000-000000000001','balcao','Legacy',80,1,true);
insert into pitacco_private.android_print_pilot(store_id,enabled) values ('f4200000-0000-0000-0000-000000000001',true);
set local role authenticated;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='f4200000-0000-0000-0000-000000000001'; a uuid:='f4300000-0000-0000-0000-000000000001'; b uuid:='f4300000-0000-0000-0000-000000000002'; w uuid:='f4300000-0000-0000-0000-000000000003';
begin
 perform public.pitacco_switch_print_device(s,w);
 perform public.pitacco_windows_ping(s,w);
 begin perform public.pitacco_set_device_print_route(s,a,'android','balcao',58,true,false);raise exception 'Test confirmation bypassed' using errcode='P0002';exception when invalid_parameter_value then null;end;
 perform public.pitacco_set_device_print_route(s,a,'android','balcao',58,true,true);
 perform public.pitacco_set_device_print_route(s,b,'android','balcao',80,true,true);
 assert (public.pitacco_device_print_config(s,a)->>'other_enabled')::boolean;
 assert (public.pitacco_device_print_config(s,w)->>'legacy_same_device')::boolean;
end $test$;
reset role;
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt,accepted_at) values ('f4400000-0000-0000-0000-000000000001','f4200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','preparing','{}',clock_timestamp());
insert into public.print_jobs(id,store_id,order_id,sector,printer,width,copy_no,request_id,receipt,receipt_text,state,created_at) values ('f4500000-0000-0000-0000-000000000001','f4200000-0000-0000-0000-000000000001','f4400000-0000-0000-0000-000000000001','balcao','Legacy',80,1,'00000000-0000-0000-0000-000000000000','{}','Fixture','pending',clock_timestamp())
 on conflict do nothing;
do $test$
declare s uuid:='f4200000-0000-0000-0000-000000000001';
begin
 assert (select count(*)=2 from pitacco_private.device_print_deliveries where store_id=s),'One original job must fan out once per enabled device';
end $test$;
set local role authenticated;
do $test$
declare s uuid:='f4200000-0000-0000-0000-000000000001'; a uuid:='f4300000-0000-0000-0000-000000000001'; b uuid:='f4300000-0000-0000-0000-000000000002'; ja uuid; jb uuid;
begin
 select id into strict ja from public.pitacco_claim_device_print(s,a) where width=58;
 select id into strict jb from public.pitacco_claim_device_print(s,b) where width=80;
 assert ja<>jb;
 assert public.pitacco_device_print_authorized_ids(s,a)?ja::text;
 assert not (public.pitacco_device_print_authorized_ids(s,b)?ja::text);
 perform public.pitacco_ack_device_print(s,a,ja,'saved');
 assert public.pitacco_begin_device_print(s,a,ja);
 assert not public.pitacco_begin_device_print(s,a,ja);
 perform public.pitacco_ack_device_print(s,a,ja,'submitted');
 assert not exists(select 1 from public.pitacco_claim_device_print(s,a));
 assert exists(select 1 from public.pitacco_claim_device_print(s,b) where id=jb);
 perform public.pitacco_ack_device_print(s,b,jb,'saved');
 assert public.pitacco_begin_device_print(s,b,jb);
 perform public.pitacco_ack_device_print(s,b,jb,'submitted');
 assert (select status='accepted' from public.orders where id='f4400000-0000-0000-0000-000000000001');
 perform set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000002',true);
 begin perform public.pitacco_claim_device_print(s,a);raise exception 'Cross-store access' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
rollback;
