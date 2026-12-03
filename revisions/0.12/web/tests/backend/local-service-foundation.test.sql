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
 assert (public.pitacco_local_service_config(s)->>'enabled')::boolean=false;
 j:=public.pitacco_save_local_service_config(s,true,true,0);
 assert (j->>'revision')::bigint=1;
 j:=public.pitacco_save_local_service_table(s,null,'Mesa 01',true,0);
 assert jsonb_array_length(j->'tables')=1;
 begin perform public.pitacco_save_local_service_table(s,null,'mesa 01',true,0);raise exception 'duplicate table allowed' using errcode='P0002';exception when unique_violation then null;end;
 begin perform public.pitacco_save_local_service_config(s,false,false,0);raise exception 'stale config accepted' using errcode='P0002';exception when serialization_failure then null;end;
 begin perform public.pitacco_local_service_config('a7200000-0000-0000-0000-000000000002');raise exception 'cross-store read accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 j:=public.pitacco_save_staff_access_proposal(s,'modifier-worker@example.invalid','Garçom',array['orders.waiter'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001';
begin
 begin perform public.pitacco_local_service_config(s);raise exception 'waiter admin read' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_save_local_service_config(s,false,false,1);raise exception 'waiter admin write' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_save_local_service_table(s,null,'Mesa ilegal',true,0);raise exception 'waiter table write' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform pitacco_private.local_service_open_tab(s,gen_random_uuid(),null,'Teste');raise exception 'private open exposed' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
reset role;
-- Exercise the internal primitive with the waiter identity in the disposable DB.
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; t uuid; tab uuid; loose uuid; req uuid:=gen_random_uuid();
begin
 select id into strict t from pitacco_private.local_service_tables where store_id=s;
 tab:=pitacco_private.local_service_open_tab(s,req,t,'');
 assert tab=pitacco_private.local_service_open_tab(s,req,t,'');
 begin perform pitacco_private.local_service_open_tab(s,gen_random_uuid(),t,'');raise exception 'two tabs on one table' using errcode='P0002';exception when unique_violation then null;end;
 loose:=pitacco_private.local_service_open_tab(s,gen_random_uuid(),null,'Comanda 10');
 assert loose is distinct from tab;
 assert not exists(select 1 from public.orders where store_id=s);
 assert not exists(select 1 from public.manual_payments where store_id=s);
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
 begin perform public.pitacco_save_local_service_config(s,false,false,1);raise exception 'disabled open tabs' using errcode='P0002';exception when object_not_in_prerequisite_state then null;end;
 begin perform public.pitacco_save_local_service_table(s,t,'Mesa 01',false,1);raise exception 'disabled occupied table' using errcode='P0002';exception when object_not_in_prerequisite_state then null;end;
 perform pitacco_private.local_service_cancel_empty_tab(s,tab);
 perform pitacco_private.local_service_cancel_empty_tab(s,loose);
 perform pitacco_private.local_service_cancel_empty_tab(s,tab);
 assert (select count(*)=2 from pitacco_private.local_service_tabs where store_id=s and status='cancelled');
 perform public.pitacco_save_local_service_config(s,false,false,1);
 begin perform pitacco_private.local_service_open_tab(s,gen_random_uuid(),t,'');raise exception 'open while disabled' using errcode='P0002';exception when object_not_in_prerequisite_state then null;end;
 assert not exists(select 1 from public.orders where store_id=s);
 assert not has_function_privilege('authenticated','pitacco_private.local_service_open_tab(uuid,uuid,uuid,text)','execute');
end $test$;
rollback;
