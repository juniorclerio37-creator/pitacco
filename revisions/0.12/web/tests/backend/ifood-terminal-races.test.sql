-- Disposable PostgreSQL fixture only; never run against production VPS.
-- Cover both order-first and event-first iFood CONCLUDED races.
begin;
set local statement_timeout='30s';
update pitacco_private.commercial_billing_control set require_selected_plan=false where singleton;
do $fixture$
declare
 s uuid:='affff002-0000-4000-8000-000000000001';
 u uuid:='affff002-0000-4000-8000-000000000002';
 c uuid:='affff002-0000-4000-8000-000000000003';
 m uuid:='affff002-0000-4000-8000-000000000004';
 o1 uuid:='affff002-0000-4000-8000-000000000005';
 o2 uuid:='affff002-0000-4000-8000-000000000006';
 ext1 uuid:='affff002-0000-4000-8000-000000000007';
 ext2 uuid:='affff002-0000-4000-8000-000000000008';
begin
 insert into auth.users(id,email) values(u,'ifood-terminal-ci@example.invalid');
 insert into public.profiles(id,email,role) values(u,'ifood-terminal-ci@example.invalid','entregador')
  on conflict(id) do update set role='entregador';
 insert into public.stores(id,name) values(s,'CI iFood terminal races');
 insert into public.couriers(id,user_id,name,fleet_type,store_id,active)
  values(c,u,'CI courier','propria',s,true);
 insert into public.pitacco_courier_auth_state(user_id,store_id,must_change_password,credentials_issued_at)
  values(u,s,false,now()-interval '1 minute');
 insert into pitacco_private.ifood_merchants(merchant_id,store_id,test_only,enabled)
  values(m,s,true,true);
 insert into public.orders(id,store_id,channel,gross,status,source,receipt)
  values(o1,s,'iFood',20,'accepted','ifood','{"ifood_status":"READY_TO_PICKUP"}'::jsonb),
        (o2,s,'iFood',25,'accepted','ifood','{"ifood_status":"READY_TO_PICKUP"}'::jsonb);
 insert into pitacco_private.ifood_order_links(external_id,order_id,merchant_id,state_rank,event_at)
  values(ext1,o1,m,3,now()),(ext2,o2,m,3,now());
 insert into public.deliveries(id,store_id,order_id,courier_id,
  customer_name,address,status,source,logistics_provider,collected_at,arrived_at)
 values
 ('affff002-0000-4000-8000-000000000009',s,o1,c,'CI cliente','CI endereço',
  'retirada','ifood','loja',now(),now()),
 ('affff002-0000-4000-8000-000000000010',s,o2,c,'CI cliente 2','CI endereço 2',
  'retirada','ifood','loja',now(),now());

 -- Event-first: fake receipt update must NOT close delivery without proof.
 update public.orders set receipt=receipt||'{"ifood_status":"CONCLUDED"}'::jsonb where id=o1;
 assert (select status='retirada' from public.deliveries where order_id=o1),
  'Unverified status must not conclude courier delivery';
 -- Return to pre-CONCLUDED, insert an already processed official event, then update receipt.
 update public.orders set receipt=receipt||'{"ifood_status":"READY_TO_PICKUP"}'::jsonb where id=o1;
 insert into pitacco_private.ifood_events(id,merchant_id,order_id,code,event_at,done_at)
  values('affff002-0000-4000-8000-000000000011',m,ext1,'CONCLUDED',now(),now());
 update public.orders set receipt=receipt||'{"ifood_status":"CONCLUDED"}'::jsonb where id=o1;
 assert (select status='entregue' and external_delivery_status='CONCLUDED'
   from public.deliveries where order_id=o1), 'Event-first race should finish courier delivery';

 -- Order-first: receipt CONCLUDED exists, then official queue marks event processed.
 update public.orders set receipt=receipt||'{"ifood_status":"CONCLUDED"}'::jsonb where id=o2;
 assert (select status='retirada' from public.deliveries where order_id=o2);
 insert into pitacco_private.ifood_events(id,merchant_id,order_id,code,event_at)
  values('affff002-0000-4000-8000-000000000012',m,ext2,'CONCLUDED',now());
 update pitacco_private.ifood_events set done_at=now()
  where id='affff002-0000-4000-8000-000000000012';
 assert (select status='entregue' from public.deliveries where order_id=o2),
  'Order-first race should finish courier delivery';
end $fixture$;
set local role authenticated;
select set_config('request.jwt.claim.sub','affff002-0000-4000-8000-000000000002',true);
do $assert$
begin
 assert public.pitacco_driver_ifood_completion_status('affff002-0000-4000-8000-000000000009'),
  'Courier must read exact official terminal status from server';
 assert public.pitacco_driver_ifood_completion_status('affff002-0000-4000-8000-000000000010');
 assert not public.pitacco_driver_ifood_completion_status('affff002-0000-4000-8000-000000000013'),
  'Unassigned deliveries cannot be marked complete';
end $assert$;
reset role;
rollback;
