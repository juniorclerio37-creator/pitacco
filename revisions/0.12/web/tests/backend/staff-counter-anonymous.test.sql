begin;
insert into auth.users(id,email,email_confirmed_at) values ('a7100000-0000-0000-0000-000000000001','modifier-manager@example.invalid',now()),('a7100000-0000-0000-0000-000000000002','modifier-worker@example.invalid',now());
insert into public.stores(id,name) values ('a7200000-0000-0000-0000-000000000001','Modifier fixture'),('a7200000-0000-0000-0000-000000000002','Other store');
insert into public.store_members(store_id,user_id,role) values ('a7200000-0000-0000-0000-000000000001','a7100000-0000-0000-0000-000000000001','gestor');
insert into public.public_menu_settings(store_id,slug,enabled,delivery_enabled,pickup_enabled,delivery_fee,payment_methods)
 values ('a7200000-0000-0000-0000-000000000001','staff-modifier-fixture',true,false,true,0,array['dinheiro'])
 on conflict(store_id) do update set slug=excluded.slug,enabled=true,pickup_enabled=true,payment_methods=excluded.payment_methods;
insert into public.products(id,store_id,name,price,cost,menu_active) values ('a7300000-0000-0000-0000-000000000001','a7200000-0000-0000-0000-000000000001','Açaí',20,5,true),('a7300000-0000-0000-0000-000000000002','a7200000-0000-0000-0000-000000000001','Outro',10,2,true),('a7300000-0000-0000-0000-000000000003','a7200000-0000-0000-0000-000000000002','Produto externo',10,2,true);
insert into public.product_option_groups(id,store_id,product_id,name,min_select,max_select) values ('a7400000-0000-0000-0000-000000000001','a7200000-0000-0000-0000-000000000001','a7300000-0000-0000-0000-000000000001','Complemento',1,1),('a7400000-0000-0000-0000-000000000002','a7200000-0000-0000-0000-000000000001','a7300000-0000-0000-0000-000000000002','Outro',0,1),('a7400000-0000-0000-0000-000000000003','a7200000-0000-0000-0000-000000000002','a7300000-0000-0000-0000-000000000003','Externo',0,1);
insert into public.product_options(id,store_id,group_id,name,additional_price,available) values
 ('a7500000-0000-0000-0000-000000000001','a7200000-0000-0000-0000-000000000001','a7400000-0000-0000-0000-000000000001','Morango',2,true),
 ('a7500000-0000-0000-0000-000000000002','a7200000-0000-0000-0000-000000000001','a7400000-0000-0000-0000-000000000001','Leite',3,true),
 ('a7500000-0000-0000-0000-000000000003','a7200000-0000-0000-0000-000000000001','a7400000-0000-0000-0000-000000000001','Oculto',5,false),
 ('a7500000-0000-0000-0000-000000000004','a7200000-0000-0000-0000-000000000001','a7400000-0000-0000-0000-000000000002','Outro',1,true),('a7500000-0000-0000-0000-000000000005','a7200000-0000-0000-0000-000000000002','a7400000-0000-0000-0000-000000000003','Complemento externo',1,true);
insert into public.acceptance_settings(store_id,source,mode,enabled) values ('a7200000-0000-0000-0000-000000000001','proprio','automatic',true) on conflict(store_id,source) do update set mode='automatic',enabled=true;
insert into public.print_sectors(store_id,sector,printer,width,copies,enabled) values ('a7200000-0000-0000-0000-000000000001','balcao','Fixture printer',80,1,true) on conflict(store_id,sector) do update set enabled=true,copies=1;
set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'modifier-worker@example.invalid','Atendente',array['orders.create'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;


select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
do $test$
declare s uuid:='a7200000-0000-0000-0000-000000000001'; req uuid:='a7600000-0000-0000-0000-000000000021'; a jsonb:='[{"product_id":"a7300000-0000-0000-0000-000000000001","quantity":1,"options":["a7500000-0000-0000-0000-000000000001"]}]'; oid uuid;
begin
 oid:=public.pitacco_staff_create_cash_counter(s,req,a,'','','',true,2200);
 assert oid=public.pitacco_staff_create_cash_counter(s,req,a,'','','',true,2200);
 begin perform public.pitacco_staff_create_cash_counter(s,req,a,'Cliente','21999990001','',false,2200);raise exception 'changed identity accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_create_cash_counter(s,gen_random_uuid(),a,'Cliente','','',true,2200);raise exception 'anonymous supplied customer accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_staff_create_cash_counter(s,gen_random_uuid(),a,'','','',false,2200);raise exception 'missing named customer accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_staff_create_cash_counter(s,gen_random_uuid(),a,'','','',true,2100);raise exception 'wrong total accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 assert not exists(select 1 from public.orders where store_id=s);
 for n in 1..6 loop perform public.pitacco_staff_create_cash_counter(s,gen_random_uuid(),a,'','','',true,2200);end loop;
end $test$;
reset role;
do $test$ declare o public.orders%rowtype;
begin
 select * into strict o from public.orders where request_id='a7600000-0000-0000-0000-000000000021';
 assert o.receipt->>'merchant_sale_mode'='balcao' and o.receipt->>'no_customer'='true' and o.receipt->>'phone'='' and o.receipt->>'payment_confirmed'='true' and o.status='accepted';
 assert (select count(*)=1 from public.manual_payments where order_id=o.id and amount=22);
 assert (select count(*)=1 from public.print_jobs where order_id=o.id and sector='balcao' and receipt->>'payment_confirmed'='true');
 assert not exists(select 1 from pitacco_private.merchant_customer_order_rows(o.store_id));
 assert not exists(select 1 from pitacco_private.loyalty_order_links where order_id=o.id);
 assert (select count(*)=7 from public.orders where store_id=o.store_id);
 assert not has_function_privilege('authenticated','pitacco_private.staff_counter_anonymous_checkout(text,uuid,text,text,text,jsonb,text,text,text)','execute');
end $test$;
rollback;
