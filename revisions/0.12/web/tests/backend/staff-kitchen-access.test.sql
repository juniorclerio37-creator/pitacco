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
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt,created_at)
values
 ('f4400000-0000-0000-0000-000000000004','f4200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','cancelled','preparing','{"display_number":"HIST-A","customer":"PRIVATE","phone":"555","total":20}',now()),
 ('f4400000-0000-0000-0000-000000000005','f4200000-0000-0000-0000-000000000002','Delivery próprio',20,'proprio','cancelled','preparing','{"display_number":"HIST-B"}',now()),
 ('f4400000-0000-0000-0000-000000000006','f4200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','cancelled','preparing','{"display_number":"HIST-OLD"}',now()-interval '31 days');
set local role authenticated;
select set_config('request.jwt.claim.sub','f4100000-0000-0000-0000-000000000001',true);
do $test$
declare s uuid:='f4200000-0000-0000-0000-000000000001'; j jsonb;
begin
 assert public.pitacco_staff_session_route()->>'mode'='legacy';
 j:=public.pitacco_save_staff_access_proposal(s,'kitchen-worker@example.invalid','Cozinha',array['orders.view','orders.prepare'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'kitchen-viewer@example.invalid','Visualização',array['orders.view','orders.history'],0);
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

 begin
  perform public.pitacco_staff_order_history(s);
  raise exception 'history without capability accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 -- Direct legacy API access must fail for an active kitchen account.
 begin
  perform public.pitacco_cancel_active_order('f4400000-0000-0000-0000-000000000001','Teste de isolamento');
  raise exception 'legacy cancellation accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_decide_pending_order('f4400000-0000-0000-0000-000000000001','rejected','Teste de isolamento');
  raise exception 'legacy order decision accepted' using errcode='P0002';
 exception when raise_exception then
  if sqlerrm <> 'Pedido indisponível para este usuário' then raise;end if;
 end;
 begin
  perform public.pitacco_period_financial_report(s,current_date,current_date);
  raise exception 'legacy financial report accepted' using errcode='P0002';
 exception when insufficient_privilege then null;
 when raise_exception then if sqlerrm not like 'Sem permissão%' then raise;end if;end;
 begin
  perform public.pitacco_order_profit_report(s,current_date,current_date);
  raise exception 'legacy profit report accepted' using errcode='P0002';
 exception when insufficient_privilege then null;
 when raise_exception then if sqlerrm not like 'Sem permissão%' then raise;end if;end;
 begin
  perform public.pitacco_store_registration(s);
  raise exception 'legacy registration read accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_switch_print_device(s,'f4300000-0000-0000-0000-000000000001');
  raise exception 'legacy print ownership accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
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
 assert jsonb_array_length(public.pitacco_staff_order_history(s))=1;
 assert public.pitacco_staff_order_history(s)::text like '%HIST-A%';
 assert public.pitacco_staff_order_history(s)::text not like '%HIST-B%' and public.pitacco_staff_order_history(s)::text not like '%HIST-OLD%';
 assert public.pitacco_staff_order_history(s)::text not like '%PRIVATE%' and public.pitacco_staff_order_history(s)::text not like '%"gross"%' and public.pitacco_staff_order_history(s)::text not like '%"phone"%';
 begin
  perform public.pitacco_staff_order_history('f4200000-0000-0000-0000-000000000002');
  raise exception 'cross-store history accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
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

 -- Privileged legacy writers cannot accidentally promote a restricted account.
 -- This includes a revoked account and a membership in another store.
 begin
  insert into public.store_members(store_id,user_id,role)
  values('f4200000-0000-0000-0000-000000000002','f4100000-0000-0000-0000-000000000002','gestor');
  raise exception 'revoked staff promoted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  update public.store_members set user_id='f4100000-0000-0000-0000-000000000003'
  where store_id='f4200000-0000-0000-0000-000000000001' and user_id='f4100000-0000-0000-0000-000000000001';
  raise exception 'legacy membership reassigned to staff' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  insert into pitacco_private.staff_restricted_identities(user_id)
  values('f4100000-0000-0000-0000-000000000001');
  raise exception 'manager converted to restricted staff' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 assert not has_function_privilege('anon','public.pitacco_staff_kitchen_orders(uuid)','EXECUTE');
 assert not has_function_privilege('anon','public.pitacco_staff_session_route()','EXECUTE');
 assert not has_function_privilege('anon','public.pitacco_staff_order_history(uuid)','EXECUTE');
 assert not has_table_privilege('authenticated','pitacco_private.staff_restricted_identities','SELECT');
 assert not has_table_privilege('authenticated','pitacco_private.staff_access_bindings','SELECT');
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('f6100000-0000-0000-0000-000000000001','cancel-owner@example.invalid',now()),
 ('f6100000-0000-0000-0000-000000000002','cancel-worker@example.invalid',now()),
 ('f6100000-0000-0000-0000-000000000003','cancel-viewer@example.invalid',now());
insert into public.stores(id,name) values ('f6200000-0000-0000-0000-000000000001','Staff cancel A'),('f6200000-0000-0000-0000-000000000002','Staff cancel B');
insert into public.store_members(store_id,user_id,role) values ('f6200000-0000-0000-0000-000000000001','f6100000-0000-0000-0000-000000000001','gestor');
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values
 ('f6400000-0000-0000-0000-000000000001','f6200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','pending','preparing','{}'),
 ('f6400000-0000-0000-0000-000000000002','f6200000-0000-0000-0000-000000000002','Delivery próprio',20,'proprio','pending','preparing','{}'),
 ('f6400000-0000-0000-0000-000000000003','f6200000-0000-0000-0000-000000000001','iFood',20,'ifood','accepted','preparing','{}');
set local role authenticated;
select set_config('request.jwt.claim.sub','f6100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='f6200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'cancel-worker@example.invalid','Cancelamento',array['orders.view','orders.cancel'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'cancel-viewer@example.invalid','Consulta',array['orders.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','f6100000-0000-0000-0000-000000000003',true);
do $test$ begin
 assert jsonb_array_length(public.pitacco_staff_kitchen_orders('f6200000-0000-0000-0000-000000000001'))=1;
 begin
 perform public.pitacco_staff_cancel_order('f6200000-0000-0000-0000-000000000001','f6400000-0000-0000-0000-000000000001','Teste');
 raise exception 'unauthorized cancellation' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f6100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='f6200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_staff_kitchen_orders(s);
 assert jsonb_array_length(j)=2;
 assert exists(select 1 from jsonb_array_elements(j) v where v->>'id'='f6400000-0000-0000-0000-000000000001' and (v->>'can_cancel')::boolean and not(v->>'can_mark_ready')::boolean);
 begin
 perform public.pitacco_staff_cancel_order(s,'f6400000-0000-0000-0000-000000000002','Teste');
 raise exception 'cross-store cancellation' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
 perform public.pitacco_staff_cancel_order(s,'f6400000-0000-0000-0000-000000000003','Teste');
 raise exception 'marketplace cancellation' using errcode='P0002';
 exception when raise_exception then if sqlerrm<>'Use o cancelamento oficial da plataforma' then raise;end if;end;
 perform public.pitacco_staff_cancel_order(s,'f6400000-0000-0000-0000-000000000001','Cliente solicitou');
 perform public.pitacco_staff_cancel_order(s,'f6400000-0000-0000-0000-000000000001','Cliente solicitou');
end $test$;
reset role;
do $test$ begin
 assert (select status='cancelled' from public.orders where id='f6400000-0000-0000-0000-000000000001');
 assert (select status='pending' from public.orders where id='f6400000-0000-0000-0000-000000000002');
 assert (select count(*)=1 from public.operation_audit where order_id='f6400000-0000-0000-0000-000000000001' and actor='f6100000-0000-0000-0000-000000000002' and action='order_cancelled');
 assert not has_function_privilege('authenticated','pitacco_private.staff_cancel_order_core(uuid,uuid,text)','EXECUTE');
 assert not has_function_privilege('anon','public.pitacco_staff_cancel_order(uuid,uuid,text)','EXECUTE');
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('f7100000-0000-0000-0000-000000000001','dispatch-owner@example.invalid',now()),
 ('f7100000-0000-0000-0000-000000000002','dispatch-worker@example.invalid',now()),
 ('f7100000-0000-0000-0000-000000000003','dispatch-kitchen@example.invalid',now());
insert into public.stores(id,name) values ('f7200000-0000-0000-0000-000000000001','Dispatch A'),('f7200000-0000-0000-0000-000000000002','Dispatch B');
insert into public.store_members(store_id,user_id,role) values ('f7200000-0000-0000-0000-000000000001','f7100000-0000-0000-0000-000000000001','gestor');
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values
 ('f7400000-0000-0000-0000-000000000001','f7200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','ready','{"display_number":"DEL-A"}'),
 ('f7400000-0000-0000-0000-000000000002','f7200000-0000-0000-0000-000000000002','Delivery próprio',20,'proprio','accepted','ready','{"display_number":"DEL-B"}'),
 ('f7400000-0000-0000-0000-000000000003','f7200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','completed','{"display_number":"DEL-DONE"}');
insert into public.deliveries(id,store_id,order_id,customer_name,address,status,source,logistics_provider) values
 ('f7500000-0000-0000-0000-000000000001','f7200000-0000-0000-0000-000000000001','f7400000-0000-0000-0000-000000000001','PRIVATE_NAME','PRIVATE_ADDRESS','pendente','proprio','loja'),
 ('f7500000-0000-0000-0000-000000000002','f7200000-0000-0000-0000-000000000002','f7400000-0000-0000-0000-000000000002','OTHER','OTHER','pendente','proprio','loja'),
 ('f7500000-0000-0000-0000-000000000003','f7200000-0000-0000-0000-000000000001','f7400000-0000-0000-0000-000000000003','PRIVATE_NAME','PRIVATE_ADDRESS','cancelada','proprio','loja');
set local role authenticated;
select set_config('request.jwt.claim.sub','f7100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='f7200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'dispatch-worker@example.invalid','Expedição',array['delivery.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'dispatch-kitchen@example.invalid','Cozinha',array['orders.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','f7100000-0000-0000-0000-000000000003',true);
do $test$ begin
 begin
 perform public.pitacco_staff_delivery_board('f7200000-0000-0000-0000-000000000001');
 raise exception 'unauthorized delivery read' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f7100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='f7200000-0000-0000-0000-000000000001'; j jsonb;
begin
 assert jsonb_array_length(public.pitacco_staff_workspaces())=1;
 assert public.pitacco_staff_session_route()->>'mode'='staff';
 assert not public.can_access_store(s);
 j:=public.pitacco_staff_delivery_board(s);
 assert jsonb_array_length(j)=1 and j->0->>'number'='DEL-A';
 assert not(j->0?'address') and not(j->0?'customer_name') and j::text not like '%PRIVATE%';
 assert not exists(select 1 from public.deliveries where store_id=s);
 begin
 perform public.pitacco_staff_kitchen_orders(s);
 raise exception 'delivery-only worker read kitchen' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
 perform public.pitacco_staff_delivery_board('f7200000-0000-0000-0000-000000000002');
 raise exception 'cross-store delivery read' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert not has_function_privilege('anon','public.pitacco_staff_delivery_board(uuid)','EXECUTE');
end $test$;
rollback;
