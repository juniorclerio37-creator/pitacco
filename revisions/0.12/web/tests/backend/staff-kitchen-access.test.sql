begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('f4100000-0000-0000-0000-000000000001','kitchen-manager@example.invalid',now()),
 ('f4100000-0000-0000-0000-000000000002','kitchen-worker@example.invalid',now()),
 ('f4100000-0000-0000-0000-000000000003','kitchen-viewer@example.invalid',now()),
 ('f4100000-0000-0000-0000-000000000004','kitchen-unconfirmed@example.invalid',null);
insert into public.stores(id,name) values ('f4200000-0000-0000-0000-000000000001','Kitchen A'),('f4200000-0000-0000-0000-000000000002','Kitchen B');
insert into public.store_members(store_id,user_id,role) values ('f4200000-0000-0000-0000-000000000001','f4100000-0000-0000-0000-000000000001','gestor');
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt,accepted_at)
values
 ('f4400000-0000-0000-0000-000000000001','f4200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','preparing','{"customer":"PRIVATE","phone":"555","address":"PRIVATE","total":20,"items":[{"name":"Produto","quantity":2,"price":10,"cost":5,"notes":"Sem cebola","options":[{"name":"Queijo","quantity":2,"price":3,"customer":"PRIVATE","options":[{"name":"Extra crocante","price":2}]}],"complements":["Granola"]}]}',now()),
 ('f4400000-0000-0000-0000-000000000002','f4200000-0000-0000-0000-000000000002','Delivery próprio',30,'proprio','accepted','preparing','{"items":[{"name":"OTHER_STORE"}]}',now()),
 ('f4400000-0000-0000-0000-000000000003','f4200000-0000-0000-0000-000000000001','iFood',20,'ifood','accepted','preparing','{}',now());
set local role authenticated;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='f4200000-0000-0000-0000-000000000001'; j jsonb;
begin
 assert public.pitacco_staff_session_route()->>'mode'='legacy';
 j:=public.pitacco_save_staff_access_proposal(s,'kitchen-worker@example.invalid','Cozinha',array['orders.view','orders.prepare'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'kitchen-viewer@example.invalid','Visualização',array['orders.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'kitchen-unconfirmed@example.invalid','Sem confirmação',array['orders.view'],0);
 begin
  perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
  raise exception 'unverified account accepted' using errcode='P0002';
 exception when raise_exception then null;end;
 j:=public.pitacco_save_staff_access_proposal(s,'unsupported@example.invalid','Financeiro',array['finance.view'],0);
 begin
  perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
  raise exception 'unsupported permissions accepted' using errcode='P0002';
 exception when invalid_parameter_value then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000002',true);
do $test$
declare s uuid:='f4200000-0000-0000-0000-000000000001'; other uuid:='f4200000-0000-0000-0000-000000000002'; j jsonb;
begin
 assert not public.is_store_manager(s);
 assert not public.can_access_store(s);
 assert not exists(select 1 from public.orders where store_id=s);
 assert jsonb_array_length(public.pitacco_staff_workspaces())=1;
 assert public.pitacco_staff_session_route()->>'mode'='staff';
 assert jsonb_array_length(public.pitacco_staff_session_route()->'workspaces')=1;
 j:=public.pitacco_staff_kitchen_orders(s);
 assert jsonb_array_length(j)=2;
 assert j::text like '%Produto%' and j::text like '%Queijo%' and j::text like '%Extra crocante%' and j::text like '%Granola%' and j::text like '%Sem cebola%';
 assert j::text not like '%"customer"%';
 assert j::text not like '%PRIVATE%' and j::text not like '%"phone"%' and j::text not like '%"price"%' and j::text not like '%"gross"%' and j::text not like '%"cost"%' and j::text not like '%OTHER_STORE%';
 begin
  perform public.pitacco_staff_kitchen_orders(other);
  raise exception 'cross store read accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_staff_mark_own_ready(s,'f4400000-0000-0000-0000-000000000002');
  raise exception 'cross store update accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_staff_mark_own_ready(s,'f4400000-0000-0000-0000-000000000003');
  raise exception 'marketplace transition accepted' using errcode='P0002';
 exception when raise_exception then null;end;
 perform public.pitacco_staff_mark_own_ready(s,'f4400000-0000-0000-0000-000000000001');
 perform public.pitacco_staff_mark_own_ready(s,'f4400000-0000-0000-0000-000000000001');
end $test$;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000003',true);
do $test$
declare s uuid:='f4200000-0000-0000-0000-000000000001';
begin
 assert jsonb_array_length(public.pitacco_staff_kitchen_orders(s))=2;
 begin
  perform public.pitacco_staff_mark_own_ready(s,'f4400000-0000-0000-0000-000000000001');
  raise exception 'view-only write accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='f4200000-0000-0000-0000-000000000001'; j jsonb;
begin
 -- Changing a saved revision revokes access until explicit reactivation.
 perform public.pitacco_save_staff_access_proposal(s,'kitchen-worker@example.invalid','Cozinha',array['orders.view'],1);
 select x into j from jsonb_array_elements(public.pitacco_list_staff_access_proposals(s)) x where x->>'email'='kitchen-viewer@example.invalid';
 perform public.pitacco_revoke_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000002',true);
do $test$
begin
 assert public.pitacco_staff_workspaces()='[]'::jsonb;
 assert public.pitacco_staff_session_route()=jsonb_build_object('mode','staff','workspaces','[]'::jsonb);
 begin
  perform public.pitacco_staff_kitchen_orders('f4200000-0000-0000-0000-000000000001');
  raise exception 'stale revision allowed' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000003',true);
do $test$ begin
 assert public.pitacco_staff_workspaces()='[]'::jsonb;
 assert public.pitacco_staff_session_route()=jsonb_build_object('mode','staff','workspaces','[]'::jsonb);
end $test$;
reset role;
do $test$
begin
 assert (select preparation_status from public.orders where id='f4400000-0000-0000-0000-000000000001')='ready';
 assert (select preparation_status from public.orders where id='f4400000-0000-0000-0000-000000000002')='preparing';
 assert (select count(*) from public.operation_audit where order_id='f4400000-0000-0000-0000-000000000001' and action='preparation_changed')=1;
 assert not exists(select 1 from public.store_members where user_id in ('f4100000-0000-0000-0000-000000000002','f4100000-0000-0000-0000-000000000003'));
 assert not has_function_privilege('anon','public.pitacco_staff_kitchen_orders(uuid)','EXECUTE');
 assert not has_function_privilege('anon','public.pitacco_staff_session_route()','EXECUTE');
 assert not has_table_privilege('authenticated','pitacco_private.staff_restricted_identities','SELECT');
 assert not has_table_privilege('authenticated','pitacco_private.staff_access_bindings','SELECT');
end $test$;
rollback;
