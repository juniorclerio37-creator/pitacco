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

update public.public_menu_settings set pdv_payment_methods=array['dinheiro','cartao_credito','pix_maquininha','voucher_vr'] where store_id='a7200000-0000-0000-0000-000000000001';
insert into pitacco_private.payment_pricing_drafts(store_id,channel,method,adjustment_bps,active_adjustment_bps,active_revision) values
 ('a7200000-0000-0000-0000-000000000001','balcao','cartao_credito',300,300,1),
 ('a7200000-0000-0000-0000-000000000001','cardapio','cartao_credito',500,500,1);
set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; j jsonb;
begin
 j:=public.pitacco_save_staff_access_proposal(s,'modifier-worker@example.invalid','Atendente',array['orders.create'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;



select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
do $test$
declare s uuid:='a7200000-0000-0000-0000-000000000001'; req uuid:='a7600000-0000-0000-0000-000000000031'; a jsonb:='[{"product_id":"a7300000-0000-0000-0000-000000000001","quantity":1,"options":["a7500000-0000-0000-0000-000000000001"]}]'; oid uuid; j jsonb; m text;
begin
 j:=public.pitacco_staff_counter_payment_options(s);
 assert jsonb_array_length(j)=4 and j @> '[{"method":"cartao_credito","adjustment_bps":300,"revision":1}]'::jsonb and j::text not like '%processing_cost%';
 begin perform public.pitacco_staff_counter_payment_options('a7200000-0000-0000-0000-000000000002');raise exception 'cross-store methods' using errcode='P0002';exception when insufficient_privilege then null;end;
 oid:=public.pitacco_staff_create_anonymous_counter(s,req,a,'','cartao_credito',2266,1);
 assert oid=public.pitacco_staff_create_anonymous_counter(s,req,a,'','cartao_credito',2266,1);
 begin perform public.pitacco_staff_create_anonymous_counter(s,req,a,'','dinheiro',2200,0);raise exception 'changed method accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_staff_create_anonymous_counter(s,gen_random_uuid(),a,'','cartao_credito',2310,1);raise exception 'wrong price accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 foreach m in array array['pix_maquininha','voucher_vr','dinheiro'] loop
  perform public.pitacco_staff_create_anonymous_counter(s,gen_random_uuid(),a,'',m,2200,0);
 end loop;
 begin perform public.pitacco_staff_create_anonymous_counter(s,gen_random_uuid(),a,'','pix_online',2200,0);raise exception 'online payment accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 assert not exists(select 1 from public.orders where store_id=s);
end $test$;
reset role;
do $test$ declare o public.orders%rowtype; s uuid:='a7200000-0000-0000-0000-000000000001';
begin
 select * into strict o from public.orders where request_id='a7600000-0000-0000-0000-000000000031';
 assert o.gross=22.66 and o.receipt->>'payment'='cartao_credito' and o.receipt->'payment_price'->>'channel'='balcao' and o.receipt->>'no_customer'='true';
 assert (select count(*)=4 from public.orders where store_id=s);
 assert (select count(*)=4 from public.manual_payments where store_id=s);
 assert (select count(*)=4 from public.print_jobs where store_id=s and receipt->>'payment_confirmed'='true');
 assert not exists(select 1 from pitacco_private.merchant_customer_order_rows(s));
end $test$;
rollback;
