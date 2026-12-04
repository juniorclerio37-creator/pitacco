-- Disposable database regression: one active occurrence, scoped manager action,
-- and a collected order's cancellation must retain the return ledger.
begin;
insert into auth.users(id,email) values
 ('10000000-0000-4000-8000-000000009001','incident-resolution-manager@example.invalid'),
 ('10000000-0000-4000-8000-000000009002','incident-resolution-driver@example.invalid'),
 ('10000000-0000-4000-8000-000000009003','incident-resolution-outsider@example.invalid');
insert into public.stores(id,name,dispatch_mode,max_orders_per_trip) values
 ('20000000-0000-4000-8000-000000009001','Incident Resolution Fixture','manual',4);
insert into public.store_members(store_id,user_id,role) values
 ('20000000-0000-4000-8000-000000009001','10000000-0000-4000-8000-000000009001','gestor');
-- Give this isolated test store a real Flex contract; keep the commercial gate enabled.
insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select '20000000-0000-4000-8000-000000009001',v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,'10000000-0000-4000-8000-000000009001'
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 where v.revision='2026-11-24-v4' and x->>'code'='free';
insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values
 ('30000000-0000-4000-8000-000000009001','10000000-0000-4000-8000-000000009002','Fixture','propria','20000000-0000-4000-8000-000000009001',true,true);
insert into public.orders(id,store_id,channel,gross,status,preparation_status,source,receipt) values
 ('40000000-0000-4000-8000-000000009001','20000000-0000-4000-8000-000000009001','Delivery próprio',20,'accepted','ready','proprio','{"logistics":"loja","items":[{"name":"Fixture","quantity":1}]}');
insert into public.deliveries(id,store_id,order_id,courier_id,customer_name,address,source,logistics_provider,status,collected_at)
 values('50000000-0000-4000-8000-000000009001','20000000-0000-4000-8000-000000009001','40000000-0000-4000-8000-000000009001','30000000-0000-4000-8000-000000009001','Fixture','Teste','proprio','loja','retirada',now());
insert into public.pitacco_delivery_incidents(id,delivery_id,store_id,order_id,courier_id,kind,actor) values
 ('60000000-0000-4000-8000-000000009001','50000000-0000-4000-8000-000000009001','20000000-0000-4000-8000-000000009001','40000000-0000-4000-8000-000000009001','30000000-0000-4000-8000-000000009001','vehicle','10000000-0000-4000-8000-000000009002');
do $test$ begin
 assert not has_function_privilege('anon','public.pitacco_cancel_incident_order(uuid,text)','execute');
 begin
  insert into public.pitacco_delivery_incidents(delivery_id,store_id,order_id,courier_id,kind,actor)
  select delivery_id,store_id,order_id,courier_id,'other',actor from public.pitacco_delivery_incidents where id='60000000-0000-4000-8000-000000009001';
  raise exception 'TEST FAILURE duplicate live occurrence';
 exception when unique_violation then null;end;
end $test$;
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000009003',true);
do $test$ begin
 begin perform public.pitacco_cancel_incident_order('60000000-0000-4000-8000-000000009001','Teste acesso');raise exception 'TEST FAILURE outsider cancellation';
 exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000009001',true);
do $test$ declare result jsonb;begin
 result:=public.pitacco_cancel_incident_order('60000000-0000-4000-8000-000000009001','Teste devolução');
 assert result->>'cancelled'='true' and result->>'returning'='true';
end $test$;
reset role;
do $test$ begin
 assert (select status='cancelled' from public.orders where id='40000000-0000-4000-8000-000000009001');
 assert (select status='cancelada' from public.deliveries where id='50000000-0000-4000-8000-000000009001');
 assert (select state='cancelled' from public.pitacco_delivery_incidents where id='60000000-0000-4000-8000-000000009001');
 assert exists(select 1 from pitacco_private.own_delivery_returns where delivery_id='50000000-0000-4000-8000-000000009001' and state='returning');
 assert exists(select 1 from pitacco_private.own_return_push_outbox where delivery_id='50000000-0000-4000-8000-000000009001');
end $test$;
rollback;
