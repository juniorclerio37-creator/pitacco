begin;
do $test$ declare j jsonb;
begin
 j:=pitacco_private.own_return_price_lines('{"subtotal":68,"items":[{"name":"Açaí","quantity":1,"unit_price":20,"modifiers":[{"price":2}],"unit_total":22},{"name":"Açaí","quantity":2,"unit_price":20,"modifiers":[{"price":3}],"unit_total":23}]}');
 assert j->0->>'unit_cents'='2200' and j->1->>'unit_cents'='2300';
 j:=pitacco_private.own_return_price_lines('{"subtotal":50,"items":[{"name":"Açaí","quantity":2,"unit_price":20,"modifiers":[{"price":2.50,"quantity":2}]}]}');
 assert j->0->>'unit_cents'='2500';
 j:=pitacco_private.own_return_price_lines('{"subtotal":40,"items":[{"name":"Açaí","quantity":2,"unit_price":20,"modifiers":[{"price":2.50}]}]}');
 assert j->0->>'unit_cents' is null;
 j:=pitacco_private.own_return_price_lines('{"items":[{"name":"Açaí","quantity":1,"unit_price":20,"modifiers":["Unknown"]}]}');
 assert j->0->>'unit_cents' is null;
 assert not has_function_privilege('anon','public.pitacco_own_return_confirm_compact(uuid,jsonb,text,boolean,boolean)','execute');
 assert not has_function_privilege('authenticated','pitacco_private.own_return_line_details(uuid)','execute');
end $test$;
rollback;

-- Exercise the public compact mutation using a disposable fixture.
begin;
insert into auth.users(id,email) values
 ('10000000-0000-4000-8000-000000009211','compact-return-manager@example.invalid'),
 ('10000000-0000-4000-8000-000000009212','compact-return-courier@example.invalid'),
 ('10000000-0000-4000-8000-000000009213','compact-return-outsider@example.invalid');
insert into public.stores(id,name,dispatch_mode,max_orders_per_trip) values
 ('20000000-0000-4000-8000-000000009211','Compact Return Fixture','manual',4);
insert into public.store_members(store_id,user_id,role) values
 ('20000000-0000-4000-8000-000000009211','10000000-0000-4000-8000-000000009211','gestor');
insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select '20000000-0000-4000-8000-000000009211',v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,'10000000-0000-4000-8000-000000009211'
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 where v.revision='2026-11-24-v4' and x->>'code'='free';
insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values
 ('30000000-0000-4000-8000-000000009211','10000000-0000-4000-8000-000000009212','Compact Return Fixture','propria','20000000-0000-4000-8000-000000009211',true,true);
insert into public.orders(id,store_id,channel,gross,status,preparation_status,source,receipt) values
 ('40000000-0000-4000-8000-000000009211','20000000-0000-4000-8000-000000009211','Delivery próprio',70.50,'accepted','ready','proprio','{"logistics":"loja","subtotal":70.50,"items":[{"name":"Fixture","quantity":3,"unit_price":20,"unit_total":23.50,"modifiers":[{"name":"Complemento","price":3.50}],"image_url":"https://example.invalid/photo.jpg"}]}');
insert into public.deliveries(id,store_id,order_id,courier_id,customer_name,address,source,logistics_provider,status,collected_at)
 values('50000000-0000-4000-8000-000000009211','20000000-0000-4000-8000-000000009211','40000000-0000-4000-8000-000000009211','30000000-0000-4000-8000-000000009211','Fixture','Teste','proprio','loja','retirada',now());

insert into pitacco_private.own_delivery_returns(delivery_id,store_id,order_id,courier_id,reason,state,items,arrived_at)
 values('50000000-0000-4000-8000-000000009211','20000000-0000-4000-8000-000000009211','40000000-0000-4000-8000-000000009211','30000000-0000-4000-8000-000000009211','damaged','at_store','[{"line":1,"name":"Fixture","quantity":3}]',now());
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000009213',true);
do $test$ begin
 begin perform public.pitacco_own_return_inspection_details('50000000-0000-4000-8000-000000009211');raise exception 'TEST FAILURE outsider details';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_own_return_confirm_compact('50000000-0000-4000-8000-000000009211','[{"line":1,"eligible":1,"quarantine":0,"damaged":1,"missing":1,"safety_checked":true}]','Ana',true,true);raise exception 'TEST FAILURE outsider confirm';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000009211',true);
do $test$ declare j jsonb;i jsonb:='[{"line":1,"eligible":1,"quarantine":0,"damaged":1,"missing":1,"safety_checked":true}]';begin
 j:=public.pitacco_own_return_inspection_details('50000000-0000-4000-8000-000000009211');
 assert j->'items'->0->>'unit_cents'='2350';
 assert j->'items'->0->>'photo_url'='https://example.invalid/photo.jpg';
 begin perform public.pitacco_own_return_confirm_compact('50000000-0000-4000-8000-000000009211',i,'Ana',true,false);raise exception 'TEST FAILURE no authorization';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_own_return_confirm_compact('50000000-0000-4000-8000-000000009211',i,'',true,true);raise exception 'TEST FAILURE no receiver';exception when invalid_parameter_value then null;end;
 j:=public.pitacco_own_return_confirm_compact('50000000-0000-4000-8000-000000009211',i,'Ana',true,true);
 assert j->>'state'='received' and j->>'received_name'='Ana' and j->>'posted'='true' and j->>'debit_cents'='4700';
 j:=public.pitacco_own_return_confirm_compact('50000000-0000-4000-8000-000000009211',i,'Ana',true,true);
 assert j->>'posted'='true';
 j:=public.pitacco_own_return_account_balances('20000000-0000-4000-8000-000000009211');
 assert (j->0->>'balance')::numeric=-47;
end $test$;
reset role;
do $test$ begin
 assert (select count(*)=1 from pitacco_private.own_return_balance_entries where delivery_id='50000000-0000-4000-8000-000000009211' and kind='debit');
 assert (select received_name='Ana' and state='received' from pitacco_private.own_delivery_returns where delivery_id='50000000-0000-4000-8000-000000009211');
 assert (select status='accepted' from public.orders where id='40000000-0000-4000-8000-000000009211');
 assert (select status='cancelada' from public.deliveries where id='50000000-0000-4000-8000-000000009211');
end $test$;
rollback;
