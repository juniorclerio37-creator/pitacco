begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('a6100000-0000-0000-0000-000000000001','scope-manager@example.invalid',now()),
 ('a6100000-0000-0000-0000-000000000002','scope-worker@example.invalid',now()),
 ('a6100000-0000-0000-0000-000000000003','scope-legacy@example.invalid',now());
insert into public.stores(id,name) values ('a6200000-0000-0000-0000-000000000001','Scope A');
insert into public.store_members(store_id,user_id,role) values ('a6200000-0000-0000-0000-000000000001','a6100000-0000-0000-0000-000000000001','gestor');
-- Simulate an old restricted identity with an obsolete mixed proposal.
insert into pitacco_private.staff_access_proposals(id,store_id,email,display_name,permissions,created_by,updated_by) values
 ('a6300000-0000-0000-0000-000000000001','a6200000-0000-0000-0000-000000000001','scope-legacy@example.invalid','Legacy',array['orders.create','finance.view'],'a6100000-0000-0000-0000-000000000001','a6100000-0000-0000-0000-000000000001');
insert into pitacco_private.staff_restricted_identities(user_id) values ('a6100000-0000-0000-0000-000000000003');
insert into pitacco_private.staff_access_bindings(proposal_id,user_id,proposal_revision,bound_by) values ('a6300000-0000-0000-0000-000000000001','a6100000-0000-0000-0000-000000000003',1,'a6100000-0000-0000-0000-000000000001');
set local role authenticated;
select set_config('request.jwt.claim.sub','a6100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a6200000-0000-0000-0000-000000000001'; p text; j jsonb;
begin
 foreach p in array array['cash.view','finance.view','finance.manage','reports.view','catalog.view','catalog.manage','inventory.view','inventory.manage','customers.view','customers.manage','loyalty.manage','couriers.manage','store.settings','integrations.manage','staff.manage'] loop
  begin perform public.pitacco_save_staff_access_proposal(s,'scope-worker@example.invalid','Worker',array['orders.create',p],0);raise exception 'obsolete permission accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 end loop;
 begin perform public.pitacco_issue_staff_invite(s,'a6300000-0000-0000-0000-000000000001',1);raise exception 'legacy invite' using errcode='P0002';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_bind_staff_kitchen(s,'a6300000-0000-0000-0000-000000000001',1);raise exception 'legacy binding' using errcode='P0002';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_save_staff_access_proposal(s,'scope-worker@example.invalid','Worker',array['cash.manage'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 assert public.is_store_manager(s);
end $test$;
select set_config('request.jwt.claim.sub','a6100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='a6200000-0000-0000-0000-000000000001';
begin
 assert public.pitacco_staff_session_route()->'workspaces'->0->'permissions'='["cash.manage"]'::jsonb;
 assert public.pitacco_staff_read_module(s,'cash.manage',0)='[]'::jsonb;
 begin perform public.pitacco_staff_read_module(s,'cash.view',0);raise exception 'cash summary accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_kitchen_orders(s);raise exception 'order list accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','a6100000-0000-0000-0000-000000000003',true);
do $test$ declare s uuid:='a6200000-0000-0000-0000-000000000001';
begin
 assert public.pitacco_staff_session_route()=jsonb_build_object('mode','staff','workspaces','[]'::jsonb);
 begin perform public.pitacco_staff_read_module(s,'orders.create',0);raise exception 'obsolete mixed access' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_read_module(s,'finance.view',0);raise exception 'obsolete finance access' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
rollback;
