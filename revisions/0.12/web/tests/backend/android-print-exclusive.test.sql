begin;
insert into auth.users(id,email) values ('f2100000-0000-0000-0000-000000000001','android-fixture@example.invalid');
insert into public.stores(id,name) values ('f2200000-0000-0000-0000-000000000001','Android print fixture'),('f2200000-0000-0000-0000-000000000002','Other print fixture');
insert into public.store_members(store_id,user_id,role) values ('f2200000-0000-0000-0000-000000000001','f2100000-0000-0000-0000-000000000001','gestor');
insert into public.print_sectors(store_id,sector,printer,width,copies,enabled) values ('f2200000-0000-0000-0000-000000000001','balcao','Thermal',80,1,true);
insert into pitacco_private.android_print_pilot(store_id,enabled) values ('f2200000-0000-0000-0000-000000000001',false);
set local role authenticated;
select set_config('request.jwt.claim.sub','f2100000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='f2200000-0000-0000-0000-000000000001'; w uuid:='f2300000-0000-0000-0000-000000000001'; a uuid:='f2300000-0000-0000-0000-000000000002';
begin
 assert not public.pitacco_android_print_enabled(s);
 begin
 perform public.pitacco_bind_android_print_device(s,a);
 raise exception 'fixture: pilot disabled' using errcode='P0002';
 exception when raise_exception then null;end;
end $test$;
reset role;
update pitacco_private.android_print_pilot set enabled=true where store_id='f2200000-0000-0000-0000-000000000001';
set local role authenticated;
do $test$
declare s uuid:='f2200000-0000-0000-0000-000000000001'; w uuid:='f2300000-0000-0000-0000-000000000001'; a uuid:='f2300000-0000-0000-0000-000000000002';
begin
 assert public.pitacco_switch_print_device(s,w)='bound';
 begin
  perform public.pitacco_bind_android_print_device(s,a);
  raise exception 'fixture: Windows binding overwritten' using errcode='P0002';
 exception when raise_exception then null;end;
 perform public.pitacco_unbind_print_device(s,w);
 perform public.pitacco_windows_ping(s,w);
 begin
  perform public.pitacco_bind_android_print_device(s,a);
  raise exception 'fixture: active Windows ignored' using errcode='P0002';
 exception when raise_exception then null;end;
end $test$;
reset role;
update public.pitacco_windows_presence set last_seen_at=now()-interval '5 minutes' where store_id='f2200000-0000-0000-0000-000000000001';
set local role authenticated;
select set_config('request.jwt.claim.sub','f2100000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='f2200000-0000-0000-0000-000000000001'; a uuid:='f2300000-0000-0000-0000-000000000002';
begin
 assert public.pitacco_bind_android_print_device(s,a)='bound';
 assert public.pitacco_bind_android_print_device(s,a)='already_bound';
 begin
  perform public.pitacco_bind_android_print_device('f2200000-0000-0000-0000-000000000002',a);
  raise exception 'fixture: cross tenant';
 exception when insufficient_privilege then null;end;
end $test$;
reset role;
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt,accepted_at)
values('f2400000-0000-0000-0000-000000000001','f2200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','preparing','{}',now());
insert into public.print_jobs(id,store_id,order_id,sector,printer,width,copy_no,request_id,receipt,receipt_text,state,device_id)
values('f2500000-0000-0000-0000-000000000001','f2200000-0000-0000-0000-000000000001','f2400000-0000-0000-0000-000000000001','balcao','Thermal',80,1,'f2600000-0000-0000-0000-000000000001','{}','Fixture','saved','f2300000-0000-0000-0000-000000000002');
set local role authenticated;
select set_config('request.jwt.claim.sub','f2100000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='f2200000-0000-0000-0000-000000000001'; a uuid:='f2300000-0000-0000-0000-000000000002'; w uuid:='f2300000-0000-0000-0000-000000000001'; j uuid:='f2500000-0000-0000-0000-000000000001';
begin
 assert public.pitacco_android_begin_print(s,a,j),'first permit';
 assert not public.pitacco_android_begin_print(s,a,j),'second permit must be denied';
 begin
  perform public.pitacco_switch_print_device(s,w);
  raise exception 'fixture: switched while saved' using errcode='P0002';
 exception when raise_exception then null;end;
 begin
  perform public.pitacco_android_begin_print(s,w,j);
  raise exception 'fixture: wrong device';
 exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$
begin
 assert not has_table_privilege('authenticated','pitacco_private.android_print_send_permits','SELECT');
 assert not has_function_privilege('anon','public.pitacco_android_begin_print(uuid,uuid,uuid)','EXECUTE');
end $test$;
rollback;
