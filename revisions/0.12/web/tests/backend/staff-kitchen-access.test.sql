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
insert into public.products(id,store_id,name,price,cost,menu_active) values ('f4500000-0000-0000-0000-000000000001','f4200000-0000-0000-0000-000000000001','Restricted catalog fixture',20,5,true);
insert into public.expenses(id,store_id,description,amount) values ('f4600000-0000-0000-0000-000000000001','f4200000-0000-0000-0000-000000000001','Restricted expense fixture',10);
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
 j:=public.pitacco_save_staff_access_proposal(s,'unsupported@example.invalid','Sem permissões',array[]::text[],0);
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
 assert not exists(select 1 from public.products where store_id=s);
 assert not exists(select 1 from public.expenses where store_id=s);
 assert jsonb_array_length(public.pitacco_staff_workspaces())=1;
 assert public.pitacco_staff_session_route()->>'mode'='staff';
 assert jsonb_array_length(public.pitacco_staff_session_route()->'workspaces')=1;

 begin
  perform public.pitacco_staff_order_history(s);
  raise exception 'history without capability accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 -- Direct legacy API access must fail for an active kitchen account.
 begin
  perform public.pitacco_merchant_create_checkout(s,gen_random_uuid(),'retirada','Cliente','21999990001','','[]'::jsonb,'dinheiro','','',null,null);
  raise exception 'legacy checkout accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.confirm_manual_payment('f4400000-0000-0000-0000-000000000001',gen_random_uuid(),20,'Teste de isolamento');
  raise exception 'legacy payment accepted' using errcode='P0002';
 exception when insufficient_privilege then null;
 when raise_exception then if sqlerrm not in ('Sem permissao','Sem permissão') then raise;end if;end;
 begin
  perform public.reprint_order('f4400000-0000-0000-0000-000000000001',gen_random_uuid(),'Teste de isolamento');
  raise exception 'legacy reprint accepted' using errcode='P0002';
 exception when insufficient_privilege then null;
 when raise_exception then if sqlerrm not in ('Sem permissao','Sem permissão') then raise;end if;end;
 begin
  perform public.claim_print_jobs(s,gen_random_uuid());
  raise exception 'legacy print claim accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_bind_android_print_device(s,gen_random_uuid());
  raise exception 'legacy Android print binding accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_commercial_amount_preview(s,null);
  raise exception 'legacy commercial preview accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 -- The current Flex dashboards remain merchant/owner only.
 begin
  perform public.pitacco_flex_store_live(s);
  raise exception 'staff accessed Flex accrual' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_owner_flex_live(s,0);
  raise exception 'staff accessed owner Flex accrual' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_owner_flex_live(null,0);
  raise exception 'staff accessed global Flex accrual' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
  perform public.pitacco_save_staff_access_proposal(s,'kitchen-worker@example.invalid','Escalation',array['staff.manage'],1);
  raise exception 'legacy staff escalation accepted' using errcode='P0002';
 exception when insufficient_privilege then null;end;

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

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('f8100000-0000-0000-0000-000000000001','modules-owner@example.invalid',now()),
 ('f8100000-0000-0000-0000-000000000002','modules-worker@example.invalid',now()),
 ('f8100000-0000-0000-0000-000000000003','modules-kitchen@example.invalid',now());
insert into public.stores(id,name) values ('f8200000-0000-0000-0000-000000000001','Modules A'),('f8200000-0000-0000-0000-000000000002','Modules B');
insert into public.store_members(store_id,user_id,role) values ('f8200000-0000-0000-0000-000000000001','f8100000-0000-0000-0000-000000000001','gestor');
insert into public.products(id,store_id,name,price,cost,menu_active) values
 ('f8300000-0000-0000-0000-000000000001','f8200000-0000-0000-0000-000000000001','Produto A',20,9,true),
 ('f8300000-0000-0000-0000-000000000002','f8200000-0000-0000-0000-000000000002','Produto B',30,15,true);
insert into public.pitacco_ingredients(store_id,name,unit,minimum,balance) values
 ('f8200000-0000-0000-0000-000000000001','Insumo A','g',100,500),
 ('f8200000-0000-0000-0000-000000000002','Insumo B','g',200,700);
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt,created_at) values
 ('f8400000-0000-0000-0000-000000000001','f8200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','preparing','{"customer":"Cliente A","phone":"21999990001","address":"PRIVATE"}',now()),
 ('f8400000-0000-0000-0000-000000000002','f8200000-0000-0000-0000-000000000002','Delivery próprio',80,'proprio','accepted','preparing','{"customer":"Cliente B","phone":"21999990002"}',now()),
 ('f8400000-0000-0000-0000-000000000003','f8200000-0000-0000-0000-000000000001','iFood',30,'ifood','accepted','preparing','{"customer":"MARKETPLACE","phone":"21999990003"}',now());
set local role authenticated;
select set_config('request.jwt.claim.sub','f8100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='f8200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'modules-worker@example.invalid','Consultas',array['catalog.view','inventory.view','customers.view','reports.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'modules-kitchen@example.invalid','Cozinha',array['orders.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','f8100000-0000-0000-0000-000000000003',true);
do $test$ declare m text; begin
 foreach m in array array['catalog.view','inventory.view','customers.view','reports.view'] loop
 begin
 perform public.pitacco_staff_read_module('f8200000-0000-0000-0000-000000000001',m,0);
 raise exception 'unauthorized module read' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 end loop;
end $test$;
select set_config('request.jwt.claim.sub','f8100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='f8200000-0000-0000-0000-000000000001'; j jsonb; m text;
begin
 assert jsonb_array_length(public.pitacco_staff_workspaces())=1;
 assert not public.can_access_store(s);
 j:=public.pitacco_staff_read_module(s,'catalog.view',0);
 assert jsonb_array_length(j)=1 and j->0->>'name'='Produto A' and not(j->0?'cost');
 assert public.pitacco_staff_read_module(s,'catalog.view',50)='[]'::jsonb;
 j:=public.pitacco_staff_read_module(s,'inventory.view',0);
 assert jsonb_array_length(j)=1 and (j->0->>'balance')::numeric=500 and not(j->0?'unit_cost');
 j:=public.pitacco_staff_read_module(s,'customers.view',0);
 assert jsonb_array_length(j)=1 and j->0->>'name'='Cliente A' and j::text not like '%PRIVATE%' and j::text not like '%MARKETPLACE%';
 j:=public.pitacco_staff_read_module(s,'reports.view',0);
 assert jsonb_array_length(j)=1 and (j->0->>'gross')::numeric=50 and (j->0->>'orders')::integer=2;
 foreach m in array array['catalog.view','inventory.view','customers.view','reports.view'] loop
 begin
 perform public.pitacco_staff_read_module('f8200000-0000-0000-0000-000000000002',m,0);
 raise exception 'cross-store module read' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 end loop;
 begin
 perform public.pitacco_staff_read_module(s,'finance.view',0);
 raise exception 'unsupported module read' using errcode='P0002';
 exception when insufficient_privilege then null;end;
 begin
 perform public.pitacco_staff_kitchen_orders(s);
 raise exception 'module user read kitchen' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert not has_function_privilege('anon','public.pitacco_staff_read_module(uuid,text,integer)','EXECUTE');
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('f9100000-0000-0000-0000-000000000001','stock-owner@example.invalid',now()),
 ('f9100000-0000-0000-0000-000000000002','stock-worker@example.invalid',now()),
 ('f9100000-0000-0000-0000-000000000003','stock-reader@example.invalid',now());
insert into public.stores(id,name) values ('f9200000-0000-0000-0000-000000000001','Stock A'),('f9200000-0000-0000-0000-000000000002','Stock B');
insert into public.store_members(store_id,user_id,role) values ('f9200000-0000-0000-0000-000000000001','f9100000-0000-0000-0000-000000000001','gestor');
insert into public.pitacco_ingredients(id,store_id,name,unit,balance) values
 ('f9300000-0000-0000-0000-000000000001','f9200000-0000-0000-0000-000000000001','A','g',500),
 ('f9300000-0000-0000-0000-000000000002','f9200000-0000-0000-0000-000000000002','B','g',500);
set local role authenticated;
select set_config('request.jwt.claim.sub','f9100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='f9200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'stock-worker@example.invalid','Estoque',array['inventory.view','inventory.manage'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'stock-reader@example.invalid','Consulta',array['inventory.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','f9100000-0000-0000-0000-000000000003',true);
do $test$ begin
 begin
 perform public.pitacco_staff_stock_movement('f9200000-0000-0000-0000-000000000001','f9300000-0000-0000-0000-000000000001','f9400000-0000-0000-0000-000000000001',100,'Compra');
 raise exception 'unauthorized stock write' using errcode='P0002';
 exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','f9100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='f9200000-0000-0000-0000-000000000001'; i uuid:='f9300000-0000-0000-0000-000000000001'; a uuid:='f9400000-0000-0000-0000-000000000001';
begin
 perform public.pitacco_staff_stock_movement(s,i,a,100,'Compra');
 perform public.pitacco_staff_stock_movement(s,i,a,100,'Compra');
 assert (public.pitacco_staff_read_module(s,'inventory.view',0)->0->>'balance')::numeric=600;
 begin perform public.pitacco_staff_stock_movement(s,i,a,200,'Compra');
 raise exception 'mismatched replay' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_stock_movement(s,'f9300000-0000-0000-0000-000000000002',gen_random_uuid(),100,'Compra');
 raise exception 'cross-store write' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform public.pitacco_staff_stock_movement(s,i,gen_random_uuid(),-50,'Consumo');
 assert (public.pitacco_staff_read_module(s,'inventory.view',0)->0->>'balance')::numeric=550;
end $test$;
reset role;
do $test$ begin
 assert (select count(*)=2 from public.pitacco_stock_movements where store_id='f9200000-0000-0000-0000-000000000001' and actor='f9100000-0000-0000-0000-000000000002');
 assert not has_function_privilege('anon','public.pitacco_staff_stock_movement(uuid,uuid,uuid,numeric,text)','EXECUTE');
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('fa100000-0000-0000-0000-000000000001','finance-owner@example.invalid',now()),
 ('fa100000-0000-0000-0000-000000000002','finance-worker@example.invalid',now()),
 ('fa100000-0000-0000-0000-000000000003','cash-worker@example.invalid',now());
insert into public.stores(id,name) values ('fa200000-0000-0000-0000-000000000001','Finance A'),('fa200000-0000-0000-0000-000000000002','Finance B');
insert into public.store_members(store_id,user_id,role) values ('fa200000-0000-0000-0000-000000000001','fa100000-0000-0000-0000-000000000001','gestor');
insert into public.orders(id,store_id,channel,gross,fees,source,status,preparation_status,receipt) values
 ('fa300000-0000-0000-0000-000000000001','fa200000-0000-0000-0000-000000000001','Delivery próprio',80,5,'proprio','accepted','preparing','{}'),
 ('fa300000-0000-0000-0000-000000000002','fa200000-0000-0000-0000-000000000002','Delivery próprio',999,20,'proprio','accepted','preparing','{}');
insert into public.store_payment_receipts(order_id,store_id,amount,recorded_at) values
 ('fa300000-0000-0000-0000-000000000001','fa200000-0000-0000-0000-000000000001',40,now()),
 ('fa300000-0000-0000-0000-000000000002','fa200000-0000-0000-0000-000000000002',999,now());
insert into public.expenses(store_id,description,amount,created_at) values ('fa200000-0000-0000-0000-000000000001','PRIVATE_EXPENSE',12,now());
set local role authenticated;
select set_config('request.jwt.claim.sub','fa100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='fa200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'finance-worker@example.invalid','Financeiro',array['finance.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'cash-worker@example.invalid','Caixa',array['cash.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','fa100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='fa200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_staff_read_module(s,'finance.view',0);
 assert jsonb_array_length(j)=5 and j::text not like '%PRIVATE_EXPENSE%';
 assert exists(select 1 from jsonb_array_elements(j) v where v->>'metric'='vendas' and (v->>'amount')::numeric=80);
 assert exists(select 1 from jsonb_array_elements(j) v where v->>'metric'='recebimentos' and (v->>'amount')::numeric=40);
 assert exists(select 1 from jsonb_array_elements(j) v where v->>'metric'='despesas' and (v->>'amount')::numeric=12);
 begin perform public.pitacco_staff_read_module('fa200000-0000-0000-0000-000000000002','finance.view',0);
 raise exception 'cross-store finance read' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_read_module(s,'cash.view',0);
 raise exception 'finance-only accessed cash workspace' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert not public.is_store_manager(s);
end $test$;
select set_config('request.jwt.claim.sub','fa100000-0000-0000-0000-000000000003',true);
do $test$ declare s uuid:='fa200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_staff_read_module(s,'cash.view',0);
 assert jsonb_array_length(j)=1 and (j->0->>'amount')::numeric=40;
 begin perform public.pitacco_staff_read_module(s,'finance.view',0);
 raise exception 'cash-only accessed finance' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert not public.is_store_manager(s);
end $test$;
reset role;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('fb100000-0000-0000-0000-000000000001','accept-owner@example.invalid',now()),
 ('fb100000-0000-0000-0000-000000000002','accept-worker@example.invalid',now()),
 ('fb100000-0000-0000-0000-000000000003','accept-reader@example.invalid',now());
insert into public.stores(id,name) values ('fb200000-0000-0000-0000-000000000001','Accept A'),('fb200000-0000-0000-0000-000000000002','Accept B');
insert into public.store_members(store_id,user_id,role) values ('fb200000-0000-0000-0000-000000000001','fb100000-0000-0000-0000-000000000001','gestor');
insert into public.pitacco_fiado_settings(store_id,enabled) values ('fb200000-0000-0000-0000-000000000001',true) on conflict(store_id) do update set enabled=true;
insert into public.pitacco_fiado_customers(id,store_id,name,phone,enabled,credit_limit,approval_mode) values
 ('fb400000-0000-0000-0000-000000000001','fb200000-0000-0000-0000-000000000001','Cliente teste','21988887777',true,100,'manual');
select set_config('pitacco.fiado_customer','fb400000-0000-0000-0000-000000000001',true);
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values
 ('fb300000-0000-0000-0000-000000000001','fb200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','pending','preparing','{"logistics":"retirada","payment":"dinheiro","items":[{"name":"Teste","quantity":1}]}'),
 ('fb300000-0000-0000-0000-000000000002','fb200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','pending','preparing','{"logistics":"retirada","payment":"dinheiro"}'),
 ('fb300000-0000-0000-0000-000000000003','fb200000-0000-0000-0000-000000000002','Delivery próprio',20,'proprio','pending','preparing','{"logistics":"retirada"}'),
 ('fb300000-0000-0000-0000-000000000004','fb200000-0000-0000-0000-000000000001','iFood',20,'ifood','pending','preparing','{}'),
 ('fb300000-0000-0000-0000-000000000005','fb200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','pending','preparing','{"payment":"fiado","phone":"21988887777"}');
select set_config('pitacco.fiado_customer','',true);
set local role authenticated;
select set_config('request.jwt.claim.sub','fb100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='fb200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'accept-worker@example.invalid','Atendimento',array['orders.view','orders.accept'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'accept-reader@example.invalid','Consulta',array['orders.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','fb100000-0000-0000-0000-000000000003',true);
do $test$ begin
 begin perform public.pitacco_staff_decide_order('fb200000-0000-0000-0000-000000000001','fb300000-0000-0000-0000-000000000001','accept',null);
 raise exception 'unauthorized accept' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','fb100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='fb200000-0000-0000-0000-000000000001'; o uuid; j jsonb;
begin
 j:=public.pitacco_staff_kitchen_orders(s);
 assert exists(select 1 from jsonb_array_elements(j) v where v->>'id'='fb300000-0000-0000-0000-000000000001' and (v->>'can_accept')::boolean);
 foreach o in array array['fb300000-0000-0000-0000-000000000003'::uuid,'fb300000-0000-0000-0000-000000000004'::uuid,'fb300000-0000-0000-0000-000000000005'::uuid] loop
 begin perform public.pitacco_staff_decide_order(s,o,'accept',null);
 raise exception 'unauthorized order accept' using errcode='P0002';exception when insufficient_privilege then null;end;
 end loop;
 perform public.pitacco_staff_decide_order(s,'fb300000-0000-0000-0000-000000000001','accept',null);
 perform public.pitacco_staff_decide_order(s,'fb300000-0000-0000-0000-000000000001','accept',null);
 perform public.pitacco_staff_decide_order(s,'fb300000-0000-0000-0000-000000000002','reject','Indisponível');
 perform public.pitacco_staff_decide_order(s,'fb300000-0000-0000-0000-000000000002','reject','Indisponível');
 assert not public.is_store_manager(s);
end $test$;
reset role;
do $test$ begin
 assert (select status='accepted' and accepted_by='fb100000-0000-0000-0000-000000000002' from public.orders where id='fb300000-0000-0000-0000-000000000001');
 assert (select status='rejected' from public.orders where id='fb300000-0000-0000-0000-000000000002');
 assert (select count(*)=1 from public.operation_audit where order_id='fb300000-0000-0000-0000-000000000001' and action='accepted');
 assert (select count(*)=1 from public.operation_audit where order_id='fb300000-0000-0000-0000-000000000002' and action='order_rejected');
 assert not has_function_privilege('authenticated','pitacco_private.staff_accept_own_core(uuid,boolean,uuid)','EXECUTE');
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('fc100000-0000-0000-0000-000000000001','reprint-owner@example.invalid',now()),
 ('fc100000-0000-0000-0000-000000000002','reprint-worker@example.invalid',now()),
 ('fc100000-0000-0000-0000-000000000003','reprint-reader@example.invalid',now());
insert into public.stores(id,name) values ('fc200000-0000-0000-0000-000000000001','Reprint A'),('fc200000-0000-0000-0000-000000000002','Reprint B');
insert into public.store_members(store_id,user_id,role) values ('fc200000-0000-0000-0000-000000000001','fc100000-0000-0000-0000-000000000001','gestor');
insert into public.print_sectors(store_id,sector,printer,width,copies,enabled) values ('fc200000-0000-0000-0000-000000000001','balcao','Thermal',80,1,true);
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values
 ('fc300000-0000-0000-0000-000000000001','fc200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','preparing','{"logistics":"retirada","items":[{"name":"Teste","quantity":1}]}'),
 ('fc300000-0000-0000-0000-000000000002','fc200000-0000-0000-0000-000000000002','Delivery próprio',20,'proprio','accepted','preparing','{}'),
 ('fc300000-0000-0000-0000-000000000003','fc200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','completed','{}');
set local role authenticated;
select set_config('request.jwt.claim.sub','fc100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='fc200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'reprint-worker@example.invalid','Atendimento',array['orders.view','orders.reprint'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'reprint-reader@example.invalid','Consulta',array['orders.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','fc100000-0000-0000-0000-000000000003',true);
do $test$ begin
 begin perform public.pitacco_staff_reprint_order('fc200000-0000-0000-0000-000000000001','fc300000-0000-0000-0000-000000000001',gen_random_uuid(),'Segunda via');
 raise exception 'unauthorized reprint' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','fc100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='fc200000-0000-0000-0000-000000000001'; o uuid; a uuid:='fc400000-0000-0000-0000-000000000001';
begin
 foreach o in array array['fc300000-0000-0000-0000-000000000002'::uuid,'fc300000-0000-0000-0000-000000000003'::uuid] loop
 begin perform public.pitacco_staff_reprint_order(s,o,gen_random_uuid(),'Segunda via');
 raise exception 'unauthorized reprint' using errcode='P0002';exception when insufficient_privilege then null;end;
 end loop;
 perform public.pitacco_staff_reprint_order(s,'fc300000-0000-0000-0000-000000000001',a,'Segunda via');
 perform public.pitacco_staff_reprint_order(s,'fc300000-0000-0000-0000-000000000001',a,'Segunda via');
 assert not public.is_store_manager(s);
end $test$;
reset role;
do $test$ begin
 assert (select count(*)=1 from public.print_jobs where order_id='fc300000-0000-0000-0000-000000000001' and request_id='fc400000-0000-0000-0000-000000000001');
 assert (select count(*)=1 from public.operation_audit where order_id='fc300000-0000-0000-0000-000000000001' and actor='fc100000-0000-0000-0000-000000000002' and action='reprint_requested');
 assert not has_function_privilege('authenticated','pitacco_private.staff_reprint_core(uuid,uuid,text,uuid)','EXECUTE');
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('fd100000-0000-0000-0000-000000000001','dispatch-action-owner@example.invalid',now()),
 ('fd100000-0000-0000-0000-000000000002','dispatch-action-worker@example.invalid',now()),
 ('fd100000-0000-0000-0000-000000000003','dispatch-action-manager@example.invalid',now()),
 ('fd100000-0000-0000-0000-000000000004','dispatch-driver1@example.invalid',now()),
 ('fd100000-0000-0000-0000-000000000005','dispatch-driver2@example.invalid',now());
insert into public.stores(id,name,dispatch_mode,max_orders_per_trip,delivery_mode) values ('fd200000-0000-0000-0000-000000000001','Dispatch Actions','manual',4,'propria'),('fd200000-0000-0000-0000-000000000002','Other','manual',4,'propria');
insert into public.store_members(store_id,user_id,role) values ('fd200000-0000-0000-0000-000000000001','fd100000-0000-0000-0000-000000000001','gestor');
insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values
 ('fd300000-0000-0000-0000-000000000001','fd100000-0000-0000-0000-000000000004','Driver 1','propria','fd200000-0000-0000-0000-000000000001',true,true),
 ('fd300000-0000-0000-0000-000000000002','fd100000-0000-0000-0000-000000000005','Driver 2','propria','fd200000-0000-0000-0000-000000000001',true,true);
insert into public.orders(id,store_id,channel,gross,status,preparation_status,source,receipt) values
 ('fd400000-0000-0000-0000-000000000001','fd200000-0000-0000-0000-000000000001','Delivery próprio',25,'accepted','ready','proprio','{"logistics":"loja"}');
insert into public.deliveries(id,store_id,order_id,customer_name,address,source,logistics_provider,deliver_by) values
 ('fd500000-0000-0000-0000-000000000001','fd200000-0000-0000-0000-000000000001','fd400000-0000-0000-0000-000000000001','Fixture','Test','proprio','loja',now()+interval '1 hour');
set local role authenticated;
select set_config('request.jwt.claim.sub','fd100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='fd200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'dispatch-action-worker@example.invalid','Alocação',array['delivery.view','delivery.assign'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'dispatch-action-manager@example.invalid','Ocorrências',array['delivery.view','delivery.manage'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','fd100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='fd200000-0000-0000-0000-000000000001'; d uuid:='fd500000-0000-0000-0000-000000000001'; c1 uuid:='fd300000-0000-0000-0000-000000000001'; c2 uuid:='fd300000-0000-0000-0000-000000000002';
begin
 assert jsonb_array_length(public.pitacco_staff_dispatch_couriers(s))=2;
 perform public.pitacco_staff_dispatch_action(s,d,null,c1,'assign',false);
 perform public.pitacco_staff_dispatch_action(s,d,c1,c2,'reassign',false);
 assert public.pitacco_staff_delivery_board(s)->0->>'courier_id'=c2::text;
 begin perform public.pitacco_staff_dispatch_action(s,d,c2,null,'remove',false);
 raise exception 'unauthorized remove' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert not public.is_store_manager(s);
end $test$;
select set_config('request.jwt.claim.sub','fd100000-0000-0000-0000-000000000003',true);
do $test$ declare s uuid:='fd200000-0000-0000-0000-000000000001'; d uuid:='fd500000-0000-0000-0000-000000000001'; c2 uuid:='fd300000-0000-0000-0000-000000000002';
begin
 perform public.pitacco_staff_dispatch_action(s,d,c2,null,'remove',false);
 assert (public.pitacco_staff_delivery_board(s)->0->>'hold')::boolean;
 perform public.pitacco_staff_dispatch_action(s,d,null,null,'resume',false);
 assert not (public.pitacco_staff_delivery_board(s)->0->>'hold')::boolean;
 begin perform public.pitacco_staff_dispatch_couriers(s);
 raise exception 'unauthorized courier list' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
reset role;
do $test$ begin
 assert (select courier_id is null and status='pendente' and not manual_dispatch_hold from public.deliveries where id='fd500000-0000-0000-0000-000000000001');
 assert not has_function_privilege('authenticated','pitacco_private.staff_assign_route(uuid,uuid,boolean,boolean,uuid)','EXECUTE');
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('fe100000-0000-0000-0000-000000000001','adminwrite-owner@example.invalid',now()),
 ('fe100000-0000-0000-0000-000000000002','adminwrite-worker@example.invalid',now()),
 ('fe100000-0000-0000-0000-000000000003','adminwrite-reader@example.invalid',now());
insert into public.stores(id,name) values ('fe200000-0000-0000-0000-000000000001','Admin Write A'),('fe200000-0000-0000-0000-000000000002','Admin Write B');
insert into public.store_members(store_id,user_id,role) values ('fe200000-0000-0000-0000-000000000001','fe100000-0000-0000-0000-000000000001','gestor');
insert into public.products(id,store_id,name,price,cost,menu_active) values
 ('fe300000-0000-0000-0000-000000000001','fe200000-0000-0000-0000-000000000001','A',20,5,true),
 ('fe300000-0000-0000-0000-000000000002','fe200000-0000-0000-0000-000000000002','B',30,10,true);
set local role authenticated;
select set_config('request.jwt.claim.sub','fe100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='fe200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'adminwrite-worker@example.invalid','Operações',array['catalog.view','catalog.manage','finance.view','finance.manage'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'adminwrite-reader@example.invalid','Consulta',array['catalog.view','finance.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','fe100000-0000-0000-0000-000000000003',true);
do $test$ declare s uuid:='fe200000-0000-0000-0000-000000000001'; begin
 begin perform public.pitacco_staff_product_visibility(s,'fe300000-0000-0000-0000-000000000001',true,false);
 raise exception 'unauthorized catalog write' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_record_expense(s,gen_random_uuid(),'Compra',12);
 raise exception 'unauthorized expense' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','fe100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='fe200000-0000-0000-0000-000000000001'; a uuid:='fe400000-0000-0000-0000-000000000001'; p uuid:='fe300000-0000-0000-0000-000000000001';
begin
 perform public.pitacco_staff_product_visibility(s,p,true,false);
 begin perform public.pitacco_staff_product_visibility(s,p,true,true);
 raise exception 'stale product update' using errcode='P0002';exception when serialization_failure then null;end;
 begin perform public.pitacco_staff_product_visibility(s,'fe300000-0000-0000-0000-000000000002',true,false);
 raise exception 'cross-store product' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform public.pitacco_staff_record_expense(s,a,'Compra',12.50);
 perform public.pitacco_staff_record_expense(s,a,'Compra',12.50);
 begin perform public.pitacco_staff_record_expense(s,a,'Compra',15);
 raise exception 'mismatched expense' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_record_expense('fe200000-0000-0000-0000-000000000002',gen_random_uuid(),'Compra',12);
 raise exception 'cross-store expense' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert not public.is_store_manager(s);
end $test$;
reset role;
do $test$ begin
 assert (select not menu_active and price=20 and cost=5 from public.products where id='fe300000-0000-0000-0000-000000000001');
 assert (select menu_active from public.products where id='fe300000-0000-0000-0000-000000000002');
 assert (select count(*)=1 from public.expenses where id='fe400000-0000-0000-0000-000000000001' and amount=12.50);
 assert (select count(*)=2 from public.operation_audit where actor='fe100000-0000-0000-0000-000000000002' and action in ('staff_product_visibility','staff_expense_recorded'));
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('ff100000-0000-0000-0000-000000000001','cashwrite-owner@example.invalid',now()),
 ('ff100000-0000-0000-0000-000000000002','cashwrite-worker@example.invalid',now()),
 ('ff100000-0000-0000-0000-000000000003','cashwrite-reader@example.invalid',now()),
 ('ff100000-0000-0000-0000-000000000004','cashwrite-driver@example.invalid',now());
insert into public.stores(id,name) values ('ff200000-0000-0000-0000-000000000001','Cash A'),('ff200000-0000-0000-0000-000000000002','Cash B');
insert into public.store_members(store_id,user_id,role) values ('ff200000-0000-0000-0000-000000000001','ff100000-0000-0000-0000-000000000001','gestor');
insert into public.couriers(id,user_id,store_id,name,fleet_type,active,available) values
 ('ff300000-0000-0000-0000-000000000001','ff100000-0000-0000-0000-000000000004','ff200000-0000-0000-0000-000000000001','Original','propria',true,true);
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values
 ('ff400000-0000-0000-0000-000000000001','ff200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','ready','{"logistics":"retirada","payment":"dinheiro"}'),
 ('ff400000-0000-0000-0000-000000000002','ff200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','ready','{"logistics":"retirada","payment":"pix_manual"}'),
 ('ff400000-0000-0000-0000-000000000003','ff200000-0000-0000-0000-000000000002','Delivery próprio',20,'proprio','accepted','ready','{"logistics":"retirada","payment":"dinheiro"}');
set local role authenticated;
select set_config('request.jwt.claim.sub','ff100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='ff200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'cashwrite-worker@example.invalid','Caixa e frota',array['cash.view','cash.manage','couriers.manage'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'cashwrite-reader@example.invalid','Consulta',array['cash.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','ff100000-0000-0000-0000-000000000003',true);
do $test$ declare s uuid:='ff200000-0000-0000-0000-000000000001'; begin
 begin perform public.pitacco_staff_confirm_cash(s,'ff400000-0000-0000-0000-000000000001',gen_random_uuid(),20,'Retirada presencial');
 raise exception 'unauthorized cash' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_courier_rename(s,'ff300000-0000-0000-0000-000000000001','Original','Novo');
 raise exception 'unauthorized rename' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','ff100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='ff200000-0000-0000-0000-000000000001'; a uuid:='ff500000-0000-0000-0000-000000000001'; o uuid;
begin
 assert jsonb_array_length(public.pitacco_staff_read_module(s,'cash.manage',0))=1;
 foreach o in array array['ff400000-0000-0000-0000-000000000002'::uuid,'ff400000-0000-0000-0000-000000000003'::uuid] loop
 begin perform public.pitacco_staff_confirm_cash(s,o,gen_random_uuid(),20,'Retirada presencial');
 raise exception 'unauthorized order' using errcode='P0002';exception when insufficient_privilege then null;end;
 end loop;
 perform public.pitacco_staff_confirm_cash(s,'ff400000-0000-0000-0000-000000000001',a,20,'Retirada presencial');
 perform public.pitacco_staff_confirm_cash(s,'ff400000-0000-0000-0000-000000000001',a,20,'Retirada presencial');
 assert public.pitacco_staff_read_module(s,'cash.manage',0)='[]'::jsonb;
 assert jsonb_array_length(public.pitacco_staff_read_module(s,'couriers.manage',0))=1;
 perform public.pitacco_staff_courier_rename(s,'ff300000-0000-0000-0000-000000000001','Original','Novo');
 begin perform public.pitacco_staff_courier_rename(s,'ff300000-0000-0000-0000-000000000001','Original','Outro');
 raise exception 'stale courier' using errcode='P0002';exception when serialization_failure then null;end;
 assert not public.is_store_manager(s);
end $test$;
reset role;
do $test$ begin
 assert (select count(*)=1 from public.manual_payments where order_id='ff400000-0000-0000-0000-000000000001' and request_id='ff500000-0000-0000-0000-000000000001');
 assert (select name='Novo' and active and available and user_id='ff100000-0000-0000-0000-000000000004' from public.couriers where id='ff300000-0000-0000-0000-000000000001');
 assert not has_function_privilege('authenticated','pitacco_private.staff_confirm_cash_core(uuid,uuid,numeric,text,uuid)','EXECUTE');
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('a1100000-0000-0000-0000-000000000001','create-owner@example.invalid',now()),
 ('a1100000-0000-0000-0000-000000000002','create-worker@example.invalid',now()),
 ('a1100000-0000-0000-0000-000000000003','create-reader@example.invalid',now()),
 ('a1100000-0000-0000-0000-000000000004','create-only@example.invalid',now());
insert into public.stores(id,name) values ('a1200000-0000-0000-0000-000000000001','Create A'),('a1200000-0000-0000-0000-000000000002','Create B');
insert into public.store_members(store_id,user_id,role) values ('a1200000-0000-0000-0000-000000000001','a1100000-0000-0000-0000-000000000001','gestor');
insert into public.public_menu_settings(store_id,slug,enabled,delivery_enabled,pickup_enabled,delivery_fee,payment_methods) values
 ('a1200000-0000-0000-0000-000000000001','staff-create-fixture',true,false,true,0,array['dinheiro'])
 on conflict(store_id) do update set slug=excluded.slug,enabled=true,pickup_enabled=true,payment_methods=excluded.payment_methods;
insert into public.products(id,store_id,name,price,cost,menu_active) values
 ('a1300000-0000-0000-0000-000000000001','a1200000-0000-0000-0000-000000000001','A',20,5,true),
 ('a1300000-0000-0000-0000-000000000002','a1200000-0000-0000-0000-000000000002','B',30,10,true),
 ('a1300000-0000-0000-0000-000000000003','a1200000-0000-0000-0000-000000000001','C',15,4,true);
set local role authenticated;
select set_config('request.jwt.claim.sub','a1100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a1200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'create-worker@example.invalid','Atendimento',array['orders.view','orders.create','store.settings'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'create-reader@example.invalid','Consulta',array['orders.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'create-only@example.invalid','Garçom',array['orders.create'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','a1100000-0000-0000-0000-000000000003',true);
do $test$ declare s uuid:='a1200000-0000-0000-0000-000000000001'; begin
 begin perform public.pitacco_staff_create_pickup(s,gen_random_uuid(),'a1300000-0000-0000-0000-000000000001',1,'Cliente','21999990001','');
 raise exception 'unauthorized create' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_create_pickup_cart(s,gen_random_uuid(),'[{"product_id":"a1300000-0000-0000-0000-000000000001","quantity":1}]','Cliente','21999990001','');
 raise exception 'unauthorized cart' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_pause_store(s,0,true);
 raise exception 'unauthorized pause' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','a1100000-0000-0000-0000-000000000004',true);
do $test$ declare s uuid:='a1200000-0000-0000-0000-000000000001'; o uuid; j jsonb;
begin
 j:=public.pitacco_staff_session_route();
 assert j->>'mode'='staff' and jsonb_array_length(j->'workspaces')=1;
 assert j->'workspaces'->0->'permissions'='["orders.create"]'::jsonb;
 assert jsonb_array_length(public.pitacco_staff_read_module(s,'orders.create',0))=2;
 o:=public.pitacco_staff_create_pickup_cart(s,'a1400000-0000-0000-0000-000000000003','[{"product_id":"a1300000-0000-0000-0000-000000000001","quantity":1}]','Cliente','21999990001','');
 assert o is not null;
 assert not public.can_access_store(s) and not public.is_store_manager(s);
 assert not exists(select 1 from public.orders where store_id=s);
 begin perform public.pitacco_staff_kitchen_orders(s);raise exception 'create-only read' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_order_history(s);raise exception 'create-only history' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_mark_own_ready(s,o);raise exception 'create-only prepare' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_cancel_order(s,o,'Teste de autorização');raise exception 'create-only cancel' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_confirm_cash(s,o,gen_random_uuid(),20,'Teste de autorização');raise exception 'create-only cash' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_read_module(s,'finance.view',0);raise exception 'create-only finance' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_read_module(s,'customers.view',0);raise exception 'create-only CRM' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_flex_store_live(s);raise exception 'create-only Flex' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','a1100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='a1200000-0000-0000-0000-000000000001'; a uuid:='a1400000-0000-0000-0000-000000000001'; p uuid:='a1300000-0000-0000-0000-000000000001'; o uuid; rev integer;
begin
 assert jsonb_array_length(public.pitacco_staff_read_module(s,'orders.create',0))=2;
 begin perform public.pitacco_staff_create_pickup(s,gen_random_uuid(),'a1300000-0000-0000-0000-000000000002',1,'Cliente','21999990001','');
 raise exception 'cross-store product' using errcode='P0002';exception when insufficient_privilege then null;end;
 o:=public.pitacco_staff_create_pickup(s,a,p,2,'Cliente','21999990001','');
 assert o=public.pitacco_staff_create_pickup(s,a,p,2,'Cliente','21999990001','');
 begin perform public.pitacco_staff_create_pickup(s,a,p,3,'Cliente','21999990001','');
 raise exception 'mismatched request' using errcode='P0002';exception when insufficient_privilege then null;end;

 o:=public.pitacco_staff_create_pickup_cart(s,'a1400000-0000-0000-0000-000000000002','[{"product_id":"a1300000-0000-0000-0000-000000000003","quantity":2},{"product_id":"a1300000-0000-0000-0000-000000000001","quantity":1}]','Cliente','21999990001','');
 assert o=public.pitacco_staff_create_pickup_cart(s,'a1400000-0000-0000-0000-000000000002','[{"product_id":"a1300000-0000-0000-0000-000000000001","quantity":1},{"product_id":"a1300000-0000-0000-0000-000000000003","quantity":2}]','Cliente','21999990001','');
 begin perform public.pitacco_staff_create_pickup_cart(s,'a1400000-0000-0000-0000-000000000002','[{"product_id":"a1300000-0000-0000-0000-000000000001","quantity":2}]','Cliente','21999990001','');
 raise exception 'cart reuse mismatch' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_create_pickup_cart(s,gen_random_uuid(),'[{"product_id":"a1300000-0000-0000-0000-000000000002","quantity":1}]','Cliente','21999990001','');
 raise exception 'cart cross store' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_create_pickup_cart(s,gen_random_uuid(),'[{"product_id":"a1300000-0000-0000-0000-000000000001","quantity":1,"price":0}]','Cliente','21999990001','');
 raise exception 'cart price injection' using errcode='P0002';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_staff_create_pickup_cart(s,gen_random_uuid(),'[{"product_id":"a1300000-0000-0000-0000-000000000001","quantity":1},{"product_id":"a1300000-0000-0000-0000-000000000001","quantity":1}]','Cliente','21999990001','');
 raise exception 'duplicate line' using errcode='P0002';exception when invalid_parameter_value then null;end;
 rev:=(public.pitacco_staff_read_module(s,'store.settings',0)->0->>'revision')::integer;
 perform public.pitacco_staff_pause_store(s,rev,true);
 assert (public.pitacco_staff_read_module(s,'store.settings',0)->0->>'paused')::boolean;
 perform public.pitacco_staff_pause_store(s,rev+1,false);
 assert not (public.pitacco_staff_read_module(s,'store.settings',0)->0->>'paused')::boolean;
 assert not public.is_store_manager(s);
end $test$;
reset role;
do $test$ begin
 assert (select count(*)=1 and min(gross)=40 from public.orders where store_id='a1200000-0000-0000-0000-000000000001' and request_id='a1400000-0000-0000-0000-000000000001');
 assert (select count(*)=1 and min(gross)=50 from public.orders where store_id='a1200000-0000-0000-0000-000000000001' and request_id='a1400000-0000-0000-0000-000000000002');
 assert (select count(*)=1 from public.operation_audit where store_id='a1200000-0000-0000-0000-000000000001' and action='staff_pickup_cart_created' and order_id=(select id from public.orders where store_id='a1200000-0000-0000-0000-000000000001' and request_id='a1400000-0000-0000-0000-000000000002'));
 assert (select count(*)=7 from public.pitacco_opening_periods where store_id='a1200000-0000-0000-0000-000000000001');
 assert not has_function_privilege('authenticated','pitacco_private.staff_checkout_core(uuid,uuid,text,text,text,text,jsonb,text,text,text,uuid,uuid)','EXECUTE');
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('a2100000-0000-0000-0000-000000000001','crm-owner@example.invalid',now()),
 ('a2100000-0000-0000-0000-000000000002','crm-worker@example.invalid',now()),
 ('a2100000-0000-0000-0000-000000000003','crm-reader@example.invalid',now());
insert into public.stores(id,name) values ('a2200000-0000-0000-0000-000000000001','CRM A'),('a2200000-0000-0000-0000-000000000002','CRM B');
insert into public.store_members(store_id,user_id,role) values ('a2200000-0000-0000-0000-000000000001','a2100000-0000-0000-0000-000000000001','gestor');
insert into public.orders(id,store_id,channel,gross,source,status,preparation_status,receipt) values
 ('a2300000-0000-0000-0000-000000000001','a2200000-0000-0000-0000-000000000001','Delivery próprio',20,'proprio','accepted','ready','{"customer":"Cliente A","phone":"21999990001"}'),
 ('a2300000-0000-0000-0000-000000000002','a2200000-0000-0000-0000-000000000002','Delivery próprio',20,'proprio','accepted','ready','{"customer":"Cliente B","phone":"21999990002"}'),
 ('a2300000-0000-0000-0000-000000000003','a2200000-0000-0000-0000-000000000001','iFood',20,'ifood','accepted','ready','{"customer":"Cliente C","phone":"21999990003"}');
insert into public.loyalty_coupons(id,store_id,code,discount_type,discount_value,kind,active) values
 ('a2400000-0000-0000-0000-000000000001','a2200000-0000-0000-0000-000000000001','PUBLICO','percent',10,'coupon',true),
 ('a2400000-0000-0000-0000-000000000002','a2200000-0000-0000-0000-000000000002','OUTRA','percent',10,'coupon',true),
 ('a2400000-0000-0000-0000-000000000003','a2200000-0000-0000-0000-000000000001','CAMPANHA','percent',10,'campaign',true);
set local role authenticated;
select set_config('request.jwt.claim.sub','a2100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a2200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'crm-worker@example.invalid','Atendimento e cupons',array['customers.view','customers.manage','loyalty.manage'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'crm-reader@example.invalid','Consulta',array['customers.view'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','a2100000-0000-0000-0000-000000000003',true);
do $test$ declare s uuid:='a2200000-0000-0000-0000-000000000001'; begin
 begin perform public.pitacco_staff_save_customer_note(s,'21999990001',0,'Observação');
 raise exception 'unauthorized note' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_suspend_coupon(s,'a2400000-0000-0000-0000-000000000001');
 raise exception 'unauthorized coupon' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','a2100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='a2200000-0000-0000-0000-000000000001'; phone_value text; coupon_value uuid;
begin
 assert jsonb_array_length(public.pitacco_staff_read_module(s,'customers.manage',0))=1;
 perform public.pitacco_staff_save_customer_note(s,'21999990001',0,'Preferência operacional');
 assert public.pitacco_staff_read_module(s,'customers.manage',0)->0->>'note'='Preferência operacional';
 foreach phone_value in array array['21999990002','21999990003'] loop
 begin perform public.pitacco_staff_save_customer_note(s,phone_value,0,'Observação');
 raise exception 'unauthorized customer' using errcode='P0002';exception when insufficient_privilege then null;end;
 end loop;
 begin perform public.pitacco_staff_save_customer_note(s,'21999990001',0,'Outra');
 raise exception 'stale note' using errcode='P0002';exception when serialization_failure then null;end;
 assert jsonb_array_length(public.pitacco_staff_read_module(s,'loyalty.manage',0))=1;
 foreach coupon_value in array array['a2400000-0000-0000-0000-000000000002'::uuid,'a2400000-0000-0000-0000-000000000003'::uuid] loop
 begin perform public.pitacco_staff_suspend_coupon(s,coupon_value);
 raise exception 'unauthorized coupon' using errcode='P0002';exception when insufficient_privilege then null;end;
 end loop;
 perform public.pitacco_staff_suspend_coupon(s,'a2400000-0000-0000-0000-000000000001');
 perform public.pitacco_staff_suspend_coupon(s,'a2400000-0000-0000-0000-000000000001');
 assert not public.is_store_manager(s);
end $test$;
select set_config('request.jwt.claim.sub','a2100000-0000-0000-0000-000000000001',true);
do $test$ begin assert public.pitacco_manager_customer_note('a2200000-0000-0000-0000-000000000001','21999990001')->>'note'='Preferência operacional';end $test$;
reset role;
do $test$ begin
 assert not has_table_privilege('authenticated','pitacco_private.staff_customer_notes','select');
 assert (select count(*)=1 from public.loyalty_coupons where id='a2400000-0000-0000-0000-000000000001' and not active);
 assert (select count(*)=1 from public.operation_audit where actor='a2100000-0000-0000-0000-000000000002' and action='staff_coupon_suspended');
end $test$;
rollback;

begin;
insert into auth.users(id,email,email_confirmed_at) values
 ('a3100000-0000-0000-0000-000000000001','supervisor-owner@example.invalid',now()),
 ('a3100000-0000-0000-0000-000000000002','supervisor-worker@example.invalid',now()),
 ('a3100000-0000-0000-0000-000000000003','supervisor-reader@example.invalid',now()),
 ('a3100000-0000-0000-0000-000000000004','supervisor-protected@example.invalid',now());
insert into public.stores(id,name) values ('a3200000-0000-0000-0000-000000000001','Supervisor A'),('a3200000-0000-0000-0000-000000000002','Supervisor B');
insert into public.store_members(store_id,user_id,role) values ('a3200000-0000-0000-0000-000000000001','a3100000-0000-0000-0000-000000000001','gestor');
insert into public.pitacco_store_payment_providers(store_id,provider,requested_enabled) values ('a3200000-0000-0000-0000-000000000001','pagbank',true);
insert into pitacco_private.ifood_central_requests(id,store_id,merchant_id,requested_by,state) values
 ('a3400000-0000-0000-0000-000000000001','a3200000-0000-0000-0000-000000000001','a3500000-0000-0000-0000-000000000001','a3100000-0000-0000-0000-000000000001','pending'),
 ('a3400000-0000-0000-0000-000000000002','a3200000-0000-0000-0000-000000000001','a3500000-0000-0000-0000-000000000002','a3100000-0000-0000-0000-000000000001','awaiting'),
 ('a3400000-0000-0000-0000-000000000003','a3200000-0000-0000-0000-000000000002','a3500000-0000-0000-0000-000000000003','a3100000-0000-0000-0000-000000000001','pending');
set local role authenticated;
select set_config('request.jwt.claim.sub','a3100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a3200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'supervisor-worker@example.invalid','Supervisor',array['staff.manage','integrations.manage'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 j:=public.pitacco_save_staff_access_proposal(s,'supervisor-reader@example.invalid','Cozinha',array['orders.view','orders.prepare'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 perform set_config('pitacco.test.operational_proposal',j->>'id',true);
 j:=public.pitacco_save_staff_access_proposal(s,'supervisor-protected@example.invalid','Protegido',array['staff.manage'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
 perform set_config('pitacco.test.protected_proposal',j->>'id',true);
end $test$;
select set_config('request.jwt.claim.sub','a3100000-0000-0000-0000-000000000003',true);
do $test$ declare s uuid:='a3200000-0000-0000-0000-000000000001'; begin
 begin perform public.pitacco_staff_withdraw_ifood_request(s,'a3400000-0000-0000-0000-000000000001');
 raise exception 'unauthorized withdrawal' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_revoke_operational(s,current_setting('pitacco.test.protected_proposal')::uuid,1);
 raise exception 'unauthorized revocation' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','a3100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='a3200000-0000-0000-0000-000000000001'; r uuid; j jsonb;
begin
 j:=public.pitacco_staff_read_module(s,'integrations.manage',0);
 assert jsonb_array_length(j)>=4 and j::text not like '%a3500000%' and j::text not like '%merchant_id%';
 foreach r in array array['a3400000-0000-0000-0000-000000000002'::uuid,'a3400000-0000-0000-0000-000000000003'::uuid] loop
 begin perform public.pitacco_staff_withdraw_ifood_request(s,r);
 raise exception 'invalid withdrawal' using errcode='P0002';exception when insufficient_privilege then null;end;
 end loop;
 perform public.pitacco_staff_withdraw_ifood_request(s,'a3400000-0000-0000-0000-000000000001');
 assert jsonb_array_length(public.pitacco_staff_read_module(s,'staff.manage',0))=1;
 begin perform public.pitacco_staff_revoke_operational(s,current_setting('pitacco.test.protected_proposal')::uuid,1);
 raise exception 'privileged revocation' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform public.pitacco_staff_revoke_operational(s,current_setting('pitacco.test.operational_proposal')::uuid,1);
 assert public.pitacco_staff_read_module(s,'staff.manage',0)='[]'::jsonb;
 begin perform public.pitacco_save_staff_access_proposal(s,'supervisor-worker@example.invalid','Escalation',array['staff.manage','finance.manage','finance.view'],1);
 raise exception 'privilege escalation' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert not public.is_store_manager(s);
end $test$;
select set_config('request.jwt.claim.sub','a3100000-0000-0000-0000-000000000003',true);
do $test$ begin
 assert public.pitacco_staff_session_route()->>'mode'='staff';
 assert public.pitacco_staff_workspaces()='[]'::jsonb;
end $test$;
reset role;
do $test$ begin
 assert (select state='rejected' from pitacco_private.ifood_central_requests where id='a3400000-0000-0000-0000-000000000001');
 assert (select state='awaiting' from pitacco_private.ifood_central_requests where id='a3400000-0000-0000-0000-000000000002');
 assert (select state='pending' from pitacco_private.ifood_central_requests where id='a3400000-0000-0000-0000-000000000003');
 assert (select status='cancelled' and revision=2 from pitacco_private.staff_access_proposals where id=current_setting('pitacco.test.operational_proposal')::uuid);
 assert exists(select 1 from pitacco_private.staff_access_bindings where proposal_id=current_setting('pitacco.test.protected_proposal')::uuid);
end $test$;
rollback;
