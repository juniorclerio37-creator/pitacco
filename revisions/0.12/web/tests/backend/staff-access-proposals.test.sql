begin;
insert into auth.users(id,email) values
 ('f3100000-0000-0000-0000-000000000001','staff-manager@example.invalid'),
 ('f3100000-0000-0000-0000-000000000002','staff-worker@example.invalid'),
 ('f3100000-0000-0000-0000-000000000003','staff-other@example.invalid');
insert into public.stores(id,name) values ('f3200000-0000-0000-0000-000000000001','Staff fixture'),('f3200000-0000-0000-0000-000000000002','Other fixture');
insert into public.store_members(store_id,user_id,role) values ('f3200000-0000-0000-0000-000000000001','f3100000-0000-0000-0000-000000000001','gestor'),('f3200000-0000-0000-0000-000000000002','f3100000-0000-0000-0000-000000000003','gestor');
set local role authenticated;
select set_config('request.jwt.claim.sub','f3100000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='f3200000-0000-0000-0000-000000000001'; item jsonb; proposal uuid;
begin
 assert public.pitacco_list_staff_access_proposals(s)='[]'::jsonb;
 item:=public.pitacco_save_staff_access_proposal(s,'staff-worker@example.invalid','Cozinha',array['orders.view','orders.prepare'],0);
 proposal:=(item->>'id')::uuid;
 assert item->>'status'='pending';
 assert jsonb_array_length(public.pitacco_list_staff_access_proposals(s))=1;
 begin
  perform public.pitacco_save_staff_access_proposal(s,'staff-worker@example.invalid','Cozinha',array['orders.prepare'],1);
  raise exception 'missing dependency accepted' using errcode='P0002';
 exception when invalid_parameter_value then null;end;
 begin
  perform public.pitacco_save_staff_access_proposal(s,'staff-worker@example.invalid','Cozinha',array['admin.all'],1);
  raise exception 'unknown permission accepted' using errcode='P0002';
 exception when invalid_parameter_value then null;end;
 begin
  perform public.pitacco_save_staff_access_proposal(s,'staff-worker@example.invalid','Cozinha',array['orders.view'],0);
  raise exception 'stale revision accepted' using errcode='P0002';
 exception when serialization_failure then null;end;
 begin
  perform public.pitacco_list_staff_access_proposals('f3200000-0000-0000-0000-000000000002');
  raise exception 'cross tenant read accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 perform public.pitacco_cancel_staff_access_proposal(s,proposal,1);
 assert public.pitacco_list_staff_access_proposals(s)->0->>'status'='cancelled';
end $test$;
reset role;
do $test$
begin
 assert not exists(select 1 from public.store_members where user_id='f3100000-0000-0000-0000-000000000002');
 assert (select count(*) from pitacco_private.staff_access_proposal_audit where store_id='f3200000-0000-0000-0000-000000000001')=2;
 assert not has_function_privilege('anon','public.pitacco_list_staff_access_proposals(uuid)','execute');
 assert not has_table_privilege('authenticated','pitacco_private.staff_access_proposals','select');
end $test$;
set local role authenticated;
select set_config('request.jwt.claim.sub','f3100000-0000-0000-0000-000000000002',true);
do $test$
begin
 begin
  perform public.pitacco_list_staff_access_proposals('f3200000-0000-0000-0000-000000000001');
  raise exception 'nonmember read accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
rollback;
