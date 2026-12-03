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
 assert public.pitacco_local_service_choices(s)->>'enabled'='false';
 perform public.pitacco_save_local_service_config(s,true,true,0);
 perform public.pitacco_save_local_service_table(s,null,'Mesa 01',true,0);
 perform public.pitacco_save_local_service_table(s,null,'Mesa 02',true,0);
 j:=public.pitacco_save_staff_access_proposal(s,'modifier-worker@example.invalid','Garçom',array['orders.waiter'],0);
 perform public.pitacco_bind_staff_kitchen(s,(j->>'id')::uuid,1);
end $test$;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; a jsonb:='[{"product_id":"a7300000-0000-0000-0000-000000000001","quantity":1,"options":["a7500000-0000-0000-0000-000000000001"]}]'; req uuid:='a7600000-0000-0000-0000-000000000061'; j jsonb; choices jsonb; t uuid; t2 uuid; tab uuid;
begin
 choices:=public.pitacco_local_service_choices(s);
 assert jsonb_array_length(choices->'tables')=2 and not (choices?'total');
 t:=(choices->'tables'->0->>'id')::uuid;t2:=(choices->'tables'->1->>'id')::uuid;
 begin perform public.pitacco_local_service_launch(s,gen_random_uuid(),t2,null,'',a,'',2100);raise exception 'wrong price allowed' using errcode='P0002';exception when invalid_parameter_value then null;end;
 assert public.pitacco_local_service_choices(s)->'tables'->1->>'tab_id' is null;
 j:=public.pitacco_local_service_launch(s,req,t,null,'',a,'Sem gelo',2200);
 assert j->>'payment_status'='pending' and j->>'local_label'='Mesa 01';
 assert j=public.pitacco_local_service_launch(s,req,t,null,'',a,'Sem gelo',2200);
 begin perform public.pitacco_local_service_launch(s,req,t2,null,'',a,'Sem gelo',2200);raise exception 'changed target accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 tab:=(public.pitacco_local_service_choices(s)->'tables'->0->>'tab_id')::uuid;
 assert tab is not null;
 perform public.pitacco_local_service_launch(s,gen_random_uuid(),null,tab,'',a,'',2200);
 perform public.pitacco_local_service_launch(s,gen_random_uuid(),null,null,'10',a,'',2200);
 begin perform public.pitacco_local_service_launch(s,gen_random_uuid(),t,null,'',a,'',2200);raise exception 'stale vacant table accepted' using errcode='P0002';exception when unique_violation then null;end;
 begin perform public.pitacco_local_service_choices('a7200000-0000-0000-0000-000000000002');raise exception 'cross-store chooser accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert not exists(select 1 from public.orders where store_id=s);
end $test$;
reset role;
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001';
begin
 assert (select count(*)=3 from public.orders where store_id=s and receipt->>'merchant_sale_mode'='mesa' and receipt->>'payment_status'='pending' and status='accepted');
 assert (select count(*)=3 from pitacco_private.local_service_tab_orders where store_id=s);
 assert (select count(*)=2 from pitacco_private.local_service_tabs where store_id=s and status='open');
 assert not exists(select 1 from public.manual_payments where store_id=s);
 assert (select count(*)=3 from public.print_jobs where store_id=s and receipt->>'local_service_label' is not null);
 assert not exists(select 1 from pitacco_private.merchant_customer_order_rows(s));
 assert not has_function_privilege('authenticated','pitacco_private.local_service_checkout(text,uuid,text,text,text,jsonb,text,text,text)','execute');
end $test$;

set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; j jsonb; d jsonb; tab uuid;
begin
 j:=public.pitacco_local_service_overview(s);
 assert j->>'enabled'='true' and jsonb_array_length(j->'tables')=2 and jsonb_array_length(j->'standalone')=1;
 assert (j->'tables'->0->>'unpaid_total')::numeric=44 and (j->'standalone'->0->>'unpaid_total')::numeric=22;
 assert j->'tables'->1->>'tab_id' is null;
 tab:=(j->'tables'->0->>'tab_id')::uuid;
 d:=public.pitacco_local_service_tab_detail(s,tab,0);
 assert jsonb_array_length(d->'orders')=2 and (d->>'base_total')::numeric=44;
 begin perform public.pitacco_local_service_cancel_empty(s,tab);raise exception 'populated tab cancelled' using errcode='P0002';exception when object_not_in_prerequisite_state then null;end;
 begin perform public.pitacco_local_service_tab_detail('a7200000-0000-0000-0000-000000000002',tab,0);raise exception 'cross-store detail' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
 begin perform public.pitacco_local_service_overview(s);raise exception 'waiter overview' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_local_service_tab_detail(s,tab,0);raise exception 'waiter detail' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_local_service_cancel_empty(s,tab);raise exception 'waiter cancel' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;

select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; tab uuid; req uuid:=gen_random_uuid(); j jsonb; opts jsonb;
begin
 tab:=(public.pitacco_local_service_overview(s)->'tables'->0->>'tab_id')::uuid;
 opts:=public.pitacco_local_service_close_options(s,tab);
 assert (opts->>'amount')::numeric=44 and opts->>'blocked'='false';
 assert not (opts->'methods' @> '[{"method":"cartao_credito"}]'::jsonb);
 begin perform public.pitacco_local_service_close(s,tab,req,'dinheiro',4300);raise exception 'wrong total accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_local_service_close(s,tab,req,'cartao_credito',4400);raise exception 'adjusted method accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
 begin perform public.pitacco_local_service_close(s,tab,req,'dinheiro',4400);raise exception 'waiter close accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
 j:=public.pitacco_local_service_close(s,tab,req,'dinheiro',4400);
 assert j->>'status'='closed' and (j->>'amount')::numeric=44 and (j->>'order_count')::integer=2;
 assert j=public.pitacco_local_service_close(s,tab,req,'dinheiro',4400);
 begin perform public.pitacco_local_service_close(s,tab,gen_random_uuid(),'dinheiro',4400);raise exception 'second settlement accepted' using errcode='P0002';exception when object_not_in_prerequisite_state then null;end;
 assert public.pitacco_local_service_overview(s)->'tables'->0->>'tab_id' is null;
end $test$;
reset role;
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001';
begin
 assert (select count(*)=3 from public.orders where store_id=s);
 assert (select count(*)=2 and sum(amount)=44 from public.manual_payments where store_id=s);
 assert (select count(*)=1 from pitacco_private.local_service_settlements where store_id=s);
 assert (select count(*)=3 from public.print_jobs where store_id=s);
 assert (select count(*)=2 from public.orders where store_id=s and receipt->>'payment_confirmed'='true' and receipt->>'payment'='dinheiro');
end $test$;

set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; tab uuid; req uuid:=gen_random_uuid(); j jsonb; opts jsonb; fp text;
begin
 tab:=(public.pitacco_local_service_overview(s)->'standalone'->0->>'tab_id')::uuid;
 opts:=public.pitacco_local_service_priced_options(s,tab);fp:=opts->>'fingerprint';
 assert (opts->>'amount')::numeric=22;
 assert opts->'methods' @> '[{"method":"cartao_credito","total_cents":2266,"adjustment_cents":66,"revision":1}]'::jsonb;
 begin perform public.pitacco_local_service_close_priced(s,tab,req,'cartao_credito',2266,0,fp);raise exception 'stale price accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_local_service_close_priced(s,tab,req,'cartao_credito',2200,1,fp);raise exception 'wrong total accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_local_service_close_priced(s,tab,req,'cartao_credito',2266,1,repeat('a',64));raise exception 'stale tab accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
 begin perform public.pitacco_local_service_priced_options(s,tab);raise exception 'waiter price read' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_local_service_close_priced(s,tab,req,'cartao_credito',2266,1,fp);raise exception 'waiter close' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
 j:=public.pitacco_local_service_close_priced(s,tab,req,'cartao_credito',2266,1,fp);
 assert (j->>'amount')::numeric=22.66 and (j->>'base_amount')::numeric=22;
 assert j=public.pitacco_local_service_close_priced(s,tab,req,'cartao_credito',2266,1,fp);
 assert jsonb_array_length(public.pitacco_local_service_overview(s)->'standalone')=0;
end $test$;
reset role;
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001';
begin
 assert (select count(*)=3 and sum(gross)=66.66 from public.orders where store_id=s);
 assert (select count(*)=3 and sum(amount)=66.66 from public.manual_payments where store_id=s);
 assert (select count(*)=2 and sum(amount)=66.66 from pitacco_private.local_service_settlements where store_id=s);
 assert (select count(*)=3 from public.print_jobs where store_id=s);
 assert exists(select 1 from public.orders where store_id=s and gross=22.66 and receipt->'payment_price'->>'adjustment_cents'='66' and receipt->>'payment_confirmed'='true');
end $test$;

set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; day date:=(now() at time zone 'America/Sao_Paulo')::date; h jsonb; d jsonb; tab uuid;
begin
 h:=public.pitacco_local_service_history(s,day,day,0);
 assert (h->>'total_count')::integer=2 and jsonb_array_length(h->'rows')=2;
 assert h->'rows' @> '[{"settled_amount":22.66,"base_amount":22,"method":"cartao_credito"}]'::jsonb;
 select (x->>'tab_id')::uuid into tab from jsonb_array_elements(h->'rows') x where x->>'method'='cartao_credito';
 d:=public.pitacco_local_service_history_detail(s,tab,0);
 assert (d->'settlement'->>'adjustment')::numeric=0.66 and (d->'settlement'->>'amount')::numeric=22.66;
 assert jsonb_array_length(d->'orders')=1;
 assert (public.pitacco_local_service_history(s,day-1,day-1,0)->>'total_count')::integer=0;
 assert jsonb_array_length(public.pitacco_local_service_history(s,day,day,25)->'rows')=0;
 begin perform public.pitacco_local_service_history(s,day-91,day,0);raise exception 'unbounded period' using errcode='P0002';exception when invalid_parameter_value then null;end;
 perform public.pitacco_save_local_service_config(s,false,false,1);
 assert (public.pitacco_local_service_history(s,day,day,0)->>'total_count')::integer=2;
 begin perform public.pitacco_local_service_history('a7200000-0000-0000-0000-000000000002',day,day,0);raise exception 'cross-store history' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_local_service_history_detail('a7200000-0000-0000-0000-000000000002',tab,0);raise exception 'cross-store detail' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
 begin perform public.pitacco_local_service_history(s,day,day,0);raise exception 'waiter history' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_local_service_history_detail(s,tab,0);raise exception 'waiter history detail' using errcode='P0002';exception when insufficient_privilege then null;end;
end $test$;
reset role;
rollback;
