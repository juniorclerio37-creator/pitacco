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
set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'modifier-worker@example.invalid','Atendente',array['orders.create'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; req uuid:='a7600000-0000-0000-0000-000000000001'; j jsonb; oid uuid;
 a jsonb:='{"product_id":"a7300000-0000-0000-0000-000000000001","quantity":1,"options":["a7500000-0000-0000-0000-000000000001"]}';
 b jsonb:='{"product_id":"a7300000-0000-0000-0000-000000000001","quantity":2,"options":["a7500000-0000-0000-0000-000000000002"]}';
 invalid jsonb;
begin
 j:=public.pitacco_staff_read_module(s,'orders.create',0);
 assert j::text like '%Morango%' and j::text not like '%Oculto%' and j::text not like '%"cost"%' and j::text not like '%Complemento externo%' and j::text not like '%Produto externo%';
 oid:=public.pitacco_staff_create_pickup_cart(s,req,jsonb_build_array(a,b),'Cliente','21999990001','');
 assert oid=public.pitacco_staff_create_pickup_cart(s,req,jsonb_build_array(b,a),'Cliente','21999990001','');
 foreach invalid in array array[a||'{"options":[]}'::jsonb,a||'{"options":["a7500000-0000-0000-0000-000000000001","a7500000-0000-0000-0000-000000000002"]}'::jsonb] loop
  begin perform public.pitacco_staff_create_pickup_cart(s,gen_random_uuid(),jsonb_build_array(invalid),'Cliente','21999990001','');raise exception 'required/max not enforced' using errcode='P0002';exception when raise_exception then if sqlerrm not like 'Quantidade de escolhas inválida no grupo %' then raise;end if;end;
 end loop;
 foreach invalid in array array[a||'{"options":["a7500000-0000-0000-0000-000000000003"]}'::jsonb,a||'{"options":["a7500000-0000-0000-0000-000000000004"]}'::jsonb,a||'{"options":["a7500000-0000-0000-0000-000000000005"]}'::jsonb] loop
  begin perform public.pitacco_staff_create_pickup_cart(s,gen_random_uuid(),jsonb_build_array(invalid),'Cliente','21999990001','');raise exception 'unauthorized option' using errcode='P0002';exception when insufficient_privilege then null;end;
 end loop;
 begin perform public.pitacco_staff_create_pickup_cart(s,gen_random_uuid(),jsonb_build_array(a,a),'Cliente','21999990001','');raise exception 'duplicate variant' using errcode='P0002';exception when invalid_parameter_value then null;end;
 assert not exists(select 1 from public.orders where store_id=s);
end $test$;
reset role;
do $test$ begin
 assert (select count(*)=1 and min(gross)=68 from public.orders where store_id='a7200000-0000-0000-0000-000000000001');
 assert (select jsonb_array_length(receipt->'items')=2 from public.orders where request_id='a7600000-0000-0000-0000-000000000001');
end $test$;
rollback;
