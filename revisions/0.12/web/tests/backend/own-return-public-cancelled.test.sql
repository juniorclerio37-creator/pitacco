-- Synthetic tracking token, no production orders.
begin;
insert into auth.users(id,email) values
 ('10000000-0000-4000-8000-000000009311','tracking-return-manager@example.invalid'),
 ('10000000-0000-4000-8000-000000009312','tracking-return-courier@example.invalid'),
 ('10000000-0000-4000-8000-000000009313','tracking-return-outsider@example.invalid');
insert into public.stores(id,name,dispatch_mode,max_orders_per_trip) values
 ('20000000-0000-4000-8000-000000009311','Tracking Return Fixture','manual',4);
insert into public.store_members(store_id,user_id,role) values
 ('20000000-0000-4000-8000-000000009311','10000000-0000-4000-8000-000000009311','gestor');
insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select '20000000-0000-4000-8000-000000009311',v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,'10000000-0000-4000-8000-000000009311'
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 where v.revision='2026-11-24-v4' and x->>'code'='free';
insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values
 ('30000000-0000-4000-8000-000000009311','10000000-0000-4000-8000-000000009312','Tracking Return Fixture','propria','20000000-0000-4000-8000-000000009311',true,true);
insert into public.orders(id,store_id,channel,gross,status,preparation_status,source,receipt) values
 ('40000000-0000-4000-8000-000000009311','20000000-0000-4000-8000-000000009311','Delivery próprio',70.50,'accepted','ready','proprio','{"logistics":"loja","subtotal":70.50,"items":[{"name":"Fixture","quantity":3,"unit_price":20,"unit_total":23.50,"modifiers":[{"name":"Complemento","price":3.50}],"image_url":"https://example.invalid/photo.jpg"}]}');
insert into public.deliveries(id,store_id,order_id,courier_id,customer_name,address,source,logistics_provider,status,collected_at)
 values('50000000-0000-4000-8000-000000009311','20000000-0000-4000-8000-000000009311','40000000-0000-4000-8000-000000009311','30000000-0000-4000-8000-000000009311','Fixture','Teste','proprio','loja','retirada',now());

insert into pitacco_private.own_delivery_returns(delivery_id,store_id,order_id,courier_id,reason,state,items,arrived_at)
 values('50000000-0000-4000-8000-000000009311','20000000-0000-4000-8000-000000009311','40000000-0000-4000-8000-000000009311','30000000-0000-4000-8000-000000009311','damaged','at_store','[{"line":1,"name":"Fixture","quantity":3}]',now());

insert into public.public_checkouts(order_id,store_id,request_id,payload,phone,tracking_token) values
 ('40000000-0000-4000-8000-000000009311','20000000-0000-4000-8000-000000009311','70000000-0000-4000-8000-000000009311','{"fulfillment":"delivery"}','21999999999','80000000-0000-4000-8000-000000009311');
set local role anon;
do $test$ declare j jsonb;begin
 j:=public.pitacco_track_public_order('80000000-0000-4000-8000-000000009311');
 assert j->>'status'='accepted' and j->>'own_delivery_notice'='delivery_issue';
 assert j->>'delivery_code' is null and j->>'courier_position' is null;
end $test$;
reset role;
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000009311',true);
select public.pitacco_own_return_confirm_compact('50000000-0000-4000-8000-000000009311','[{"line":1,"eligible":3,"quarantine":0,"damaged":0,"missing":0,"safety_checked":true}]','Ana',false,false);
reset role;
set local role anon;
do $test$ declare j jsonb;begin
 j:=public.pitacco_track_public_order('80000000-0000-4000-8000-000000009311');
 assert j->>'status'='accepted' and j->>'own_delivery_notice'='delivery_cancelled' and j->>'delivery_status'='cancelada';
 assert j->>'delivery_code' is null and j->>'courier_position' is null and j->>'delivery_eta' is null and j->>'partner_delivery_notice' is null;
 assert public.pitacco_track_public_order('80000000-0000-4000-8000-000000009399') is null;
end $test$;
reset role;
-- The return did not mutate commercial sale status.
do $test$ begin assert (select status='accepted' from public.orders where id='40000000-0000-4000-8000-000000009311');end $test$;
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000009311',true);
select public.pitacco_cancel_active_order('40000000-0000-4000-8000-000000009311','Cancelamento de teste');
reset role;
set local role anon;
do $test$ declare j jsonb;begin
 j:=public.pitacco_track_public_order('80000000-0000-4000-8000-000000009311');
 assert j->>'status'='cancelled' and j->>'own_delivery_notice' is null and j->>'partner_delivery_notice' is null;
 assert j->>'delivery_code' is null and j->>'courier_position' is null;
end $test$;
rollback;
