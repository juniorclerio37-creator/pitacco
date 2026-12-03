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
-- Real ingredient consumption must survive purely financial refund operations.
insert into public.pitacco_ingredients(id,store_id,name,unit,minimum) values ('a7700000-0000-0000-0000-000000000001','a7200000-0000-0000-0000-000000000001','Açaí preparado','g',0);
insert into public.pitacco_stock_movements(store_id,ingredient_id,quantity,reason) values ('a7200000-0000-0000-0000-000000000001','a7700000-0000-0000-0000-000000000001',1000,'Estoque de teste');
insert into public.pitacco_recipe_lines(store_id,product_id,ingredient_id,quantity) values ('a7200000-0000-0000-0000-000000000001','a7300000-0000-0000-0000-000000000001','a7700000-0000-0000-0000-000000000001',200);
insert into public.acceptance_settings(store_id,source,mode,enabled) values ('a7200000-0000-0000-0000-000000000001','proprio','automatic',true) on conflict(store_id,source) do update set mode='automatic',enabled=true;
insert into public.print_sectors(store_id,sector,printer,width,copies,enabled) values ('a7200000-0000-0000-0000-000000000001','balcao','Fixture printer',80,1,true) on conflict(store_id,sector) do update set enabled=true,copies=1;

update public.public_menu_settings set pdv_payment_methods=array['dinheiro','cartao_credito','pix_maquininha','voucher_vr'] where store_id='a7200000-0000-0000-0000-000000000001';
insert into pitacco_private.payment_pricing_drafts(store_id,channel,method,adjustment_bps,active_adjustment_bps,active_revision) values
 ('a7200000-0000-0000-0000-000000000001','balcao','cartao_credito',300,300,1),
 ('a7200000-0000-0000-0000-000000000001','cardapio','cartao_credito',500,500,1);
-- An active loyalty program must not attach anonymous table consumption to a wallet.
insert into public.loyalty_programs(store_id,points_enabled,points_per_real,min_points_to_redeem,points_reward_cents,
 orders_enabled,orders_required,orders_reward_cents,cashback_enabled,cashback_percent,cashback_max_redeem_percent,
 referrals_enabled,referral_reward_cents,referral_welcome_cents,campaigns_enabled)
 values('a7200000-0000-0000-0000-000000000001',true,1,100,1000,true,1,500,true,10,100,true,300,200,true);
set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);



do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; j jsonb;
begin
 assert public.pitacco_local_service_choices(s)->>'enabled'='false', 'cashier assertion 1: public.pitacco_local_service_choices(s)->>''enabled''=''false''';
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
 assert jsonb_array_length(choices->'tables')=2 and not (choices?'total'), 'cashier assertion 2: jsonb_array_length(choices->''tables'')=2 and not (choices?''total'')';
 t:=(choices->'tables'->0->>'id')::uuid;t2:=(choices->'tables'->1->>'id')::uuid;
 begin perform public.pitacco_local_service_launch(s,gen_random_uuid(),t2,null,'',a,'',2100);raise exception 'wrong price allowed' using errcode='P0002';exception when invalid_parameter_value then null;end;
 assert public.pitacco_local_service_choices(s)->'tables'->1->>'tab_id' is null, 'cashier assertion 3: public.pitacco_local_service_choices(s)->''tables''->1->>''tab_id'' is null';
 j:=public.pitacco_local_service_launch(s,req,t,null,'',a,'Sem gelo',2200);
 assert j->>'payment_status'='pending' and j->>'local_label'='Mesa 01', 'cashier assertion 4: j->>''payment_status''=''pending'' and j->>''local_label''=''Mesa 01''';
 assert j=public.pitacco_local_service_launch(s,req,t,null,'',a,'Sem gelo',2200), 'cashier assertion 5: j=public.pitacco_local_service_launch(s,req,t,null,'''',a,''Sem gelo'',2200)';
 begin perform public.pitacco_local_service_launch(s,req,t2,null,'',a,'Sem gelo',2200);raise exception 'changed target accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 tab:=(public.pitacco_local_service_choices(s)->'tables'->0->>'tab_id')::uuid;
 assert tab is not null, 'cashier assertion 6: tab is not null';
 perform public.pitacco_local_service_launch(s,gen_random_uuid(),null,tab,'',a,'',2200);
 perform public.pitacco_local_service_launch(s,gen_random_uuid(),null,null,'10',a,'',2200);
 begin perform public.pitacco_local_service_launch(s,gen_random_uuid(),t,null,'',a,'',2200);raise exception 'stale vacant table accepted' using errcode='P0002';exception when unique_violation then null;end;
 begin perform public.pitacco_local_service_choices('a7200000-0000-0000-0000-000000000002');raise exception 'cross-store chooser accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert not exists(select 1 from public.orders where store_id=s), 'cashier assertion 7: not exists(select 1 from public.orders where store_id=s)';
end $test$;
reset role;
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001';
begin
 assert (select count(*)=3 from public.orders where store_id=s and receipt->>'merchant_sale_mode'='mesa' and receipt->>'payment_status'='pending' and status='accepted'), 'cashier assertion 8: (select count(*)=3 from public.orders where store_id=s and receipt->>''merchant_sale_mode''=''mesa'' and receipt->>''payment_status''=''pending'' and status=''';
 assert (select count(*)=3 from pitacco_private.local_service_tab_orders where store_id=s), 'cashier assertion 9: (select count(*)=3 from pitacco_private.local_service_tab_orders where store_id=s)';
 assert (select count(*)=2 from pitacco_private.local_service_tabs where store_id=s and status='open'), 'cashier assertion 10: (select count(*)=2 from pitacco_private.local_service_tabs where store_id=s and status=''open'')';
 assert not exists(select 1 from public.manual_payments where store_id=s), 'cashier assertion 11: not exists(select 1 from public.manual_payments where store_id=s)';
 assert (select count(*)=3 from public.print_jobs where store_id=s and receipt->>'local_service_label' is not null), 'cashier assertion 12: (select count(*)=3 from public.print_jobs where store_id=s and receipt->>''local_service_label'' is not null)';
 assert not exists(select 1 from pitacco_private.merchant_customer_order_rows(s)), 'cashier assertion 13: not exists(select 1 from pitacco_private.merchant_customer_order_rows(s))';
 assert not has_function_privilege('authenticated','pitacco_private.local_service_checkout(text,uuid,text,text,text,jsonb,text,text,text)','execute'), 'cashier assertion 14: not has_function_privilege(''authenticated'',''pitacco_private.local_service_checkout(text,uuid,text,text,text,jsonb,text,text,text)'',''execute'')';
end $test$;

-- Exercise the guard even when the usual method/permission checks would pass.
do $test$ declare o public.orders%rowtype;
begin
 select * into strict o from public.orders where store_id='a7200000-0000-0000-0000-000000000001' and request_id='a7600000-0000-0000-0000-000000000061';
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
 begin insert into public.manual_payments(order_id,store_id,request_id,amount,reference,confirmed_by) values(o.id,o.store_id,o.request_id,o.gross,'Teste fora do fechamento',auth.uid());raise exception 'manual receipt bypass' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert not exists(select 1 from public.manual_payments where order_id=o.id), 'cashier assertion 15: not exists(select 1 from public.manual_payments where order_id=o.id)';
 assert not exists(select 1 from public.store_payment_receipts where order_id=o.id), 'cashier assertion 16: not exists(select 1 from public.store_payment_receipts where order_id=o.id)';
 assert not has_table_privilege('authenticated','pitacco_private.local_service_receipt_authorizations','insert'), 'cashier assertion 17: not has_table_privilege(''authenticated'',''pitacco_private.local_service_receipt_authorizations'',''insert'')';
 assert not has_function_privilege('authenticated','public.pitacco_local_service_close(uuid,uuid,uuid,text,bigint)','execute'), 'cashier assertion 18: not has_function_privilege(''authenticated'',''public.pitacco_local_service_close(uuid,uuid,uuid,text,bigint)'',''execute'')';
 assert not has_function_privilege('authenticated','public.pitacco_local_service_close_priced(uuid,uuid,uuid,text,bigint,bigint,text)','execute'), 'cashier assertion 19: not has_function_privilege(''authenticated'',''public.pitacco_local_service_close_priced(uuid,uuid,uuid,text,bigint,bigint,text)'',''execute'')';
end $test$;
set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; tab uuid; j jsonb; opts jsonb; req uuid:=gen_random_uuid();
begin
 tab:=(public.pitacco_local_service_overview(s)->'tables'->0->>'tab_id')::uuid;
 begin perform public.pitacco_local_service_service_options(s,tab,true);raise exception 'disabled fee accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 perform public.pitacco_save_local_service_with_service(s,true,true,1,true);
 opts:=public.pitacco_local_service_service_options(s,tab,true);
 assert (opts->>'service_cents')::bigint=440, 'cashier assertion 20: (opts->>''service_cents'')::bigint=440';
 assert opts->'methods' @> '[{"method":"cartao_credito","total_cents":4972,"adjustment_cents":132}]'::jsonb, 'cashier assertion 21: opts->''methods'' @> ''[{"method":"cartao_credito","total_cents":4972,"adjustment_cents":132}]''::jsonb';
 begin perform public.pitacco_local_service_close_with_service(s,tab,req,'cartao_credito',4972,1,opts->>'fingerprint',false);raise exception 'changed selection accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
 begin perform public.pitacco_local_service_service_options(s,tab,true);raise exception 'waiter fee read' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_local_service_close_with_service(s,tab,req,'cartao_credito',4972,1,opts->>'fingerprint',true);raise exception 'waiter close' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
 j:=public.pitacco_local_service_close_with_service(s,tab,req,'cartao_credito',4972,1,opts->>'fingerprint',true);
 assert (j->>'amount')::numeric=49.72 and (j->>'service_amount')::numeric=4.40, 'cashier assertion 22: (j->>''amount'')::numeric=49.72 and (j->>''service_amount'')::numeric=4.40';
 assert j=public.pitacco_local_service_close_with_service(s,tab,req,'cartao_credito',4972,1,opts->>'fingerprint',true), 'cashier assertion 23: j=public.pitacco_local_service_close_with_service(s,tab,req,''cartao_credito'',4972,1,opts->>''fingerprint'',true)';
 assert (public.pitacco_local_service_history_detail(s,tab,0)->'settlement'->>'adjustment')::numeric=1.32, 'cashier assertion 24: (public.pitacco_local_service_history_detail(s,tab,0)->''settlement''->>''adjustment'')::numeric=1.32';
 tab:=(public.pitacco_local_service_overview(s)->'standalone'->0->>'tab_id')::uuid;
 opts:=public.pitacco_local_service_service_options(s,tab,false);
 assert (opts->>'service_cents')::bigint=0, 'cashier assertion 25: (opts->>''service_cents'')::bigint=0';
 perform public.pitacco_local_service_close_with_service(s,tab,gen_random_uuid(),'dinheiro',2200,0,opts->>'fingerprint',false);
end $test$;
reset role;
do $test$ declare s uuid:='a7200000-0000-0000-0000-000000000001';
begin
 assert (select count(*)=3 and sum(gross)=71.72 from public.orders where store_id=s), 'cashier assertion 26: (select count(*)=3 and sum(gross)=71.72 from public.orders where store_id=s)';
 assert (select count(*)=3 and sum(amount)=71.72 from public.manual_payments where store_id=s), 'cashier assertion 27: (select count(*)=3 and sum(amount)=71.72 from public.manual_payments where store_id=s)';
 assert (select sum((receipt->>'service_fee')::numeric)=4.40 from public.orders where store_id=s), 'cashier assertion 28: (select sum((receipt->>''service_fee'')::numeric)=4.40 from public.orders where store_id=s)';
 assert (select sum(pitacco_private.commission_product_base_by_source(source,receipt))=6600 from public.orders where store_id=s), 'cashier assertion 29: (select sum(pitacco_private.commission_product_base_by_source(source,receipt))=6600 from public.orders where store_id=s)';
 assert (select count(*)=3 from public.print_jobs where store_id=s), 'cashier assertion 30: (select count(*)=3 from public.print_jobs where store_id=s)';
 assert not exists(select 1 from pitacco_private.local_service_receipt_authorizations), 'cashier assertion 31: not exists(select 1 from pitacco_private.local_service_receipt_authorizations)';
 assert (select count(*)=3 and sum(amount)=71.72 from public.store_payment_receipts where store_id=s), 'cashier assertion 32: (select count(*)=3 and sum(amount)=71.72 from public.store_payment_receipts where store_id=s)';
 begin update public.orders set status='cancelled' where store_id=s;raise exception 'paid order cancelled' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert not exists(select 1 from public.orders where store_id=s and status='cancelled'), 'cashier assertion 33: not exists(select 1 from public.orders where store_id=s and status=''cancelled'')';
 -- Even privileged writers cannot alter/delete settled local receipts.
 begin update public.manual_payments set amount=amount+1 where store_id=s;raise exception 'manual receipt mutation accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin delete from public.manual_payments where store_id=s;raise exception 'manual receipt deletion accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin update public.store_payment_receipts set amount=amount+1 where store_id=s;raise exception 'ledger receipt mutation accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin delete from public.store_payment_receipts where store_id=s;raise exception 'ledger receipt deletion accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 assert (select count(*)=3 and sum(amount)=71.72 from public.manual_payments where store_id=s), 'cashier assertion 34: (select count(*)=3 and sum(amount)=71.72 from public.manual_payments where store_id=s)';
 assert (select count(*)=3 and sum(amount)=71.72 from public.store_payment_receipts where store_id=s), 'cashier assertion 35: (select count(*)=3 and sum(amount)=71.72 from public.store_payment_receipts where store_id=s)';
 assert not has_function_privilege('authenticated','pitacco_private.guard_local_service_receipt_mutation()','execute'), 'cashier assertion 36: not has_function_privilege(''authenticated'',''pitacco_private.guard_local_service_receipt_mutation()'',''execute'')';
end $test$;
do $loyalty$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; o record;
begin
 for o in select id from public.orders where store_id=s loop
  perform pitacco_private.loyalty_refresh_order(o.id);
 end loop;
 assert not exists(select 1 from pitacco_private.loyalty_customers where store_id=s),'Anonymous tabs must not create a customer';
 assert not exists(select 1 from public.loyalty_ledger where store_id=s),'Neither closing nor refreshing anonymous tabs may credit loyalty';
end $loyalty$;
-- Compare the consolidated cashier breakdown against original ledger receipts.
set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $financial$
declare s uuid:='a7200000-0000-0000-0000-000000000001'; day_br date:=(now() at time zone 'America/Sao_Paulo')::date; r jsonb;
begin
 r:=public.pitacco_local_service_financial_breakdown(s,day_br,day_br);
 assert r @> '{"closed_count":2,"base_amount":66,"service_amount":4.40,"service_count":1,"payment_increase":1.32,"increase_count":1,"payment_discount":0,"discount_count":0,"received_amount":71.72}'::jsonb, 'cashier assertion 37: r @> ''{"closed_count":2,"base_amount":66,"service_amount":4.40,"service_count":1,"payment_increase":1.32,"increase_count":1,"payment_discount":0,"disc';
 assert (r->>'base_amount')::numeric+(r->>'service_amount')::numeric+(r->>'payment_increase')::numeric-(r->>'payment_discount')::numeric=(r->>'received_amount')::numeric, 'cashier assertion 38: (r->>''base_amount'')::numeric+(r->>''service_amount'')::numeric+(r->>''payment_increase'')::numeric-(r->>''payment_discount'')::numeric=(r->>''received_amount';
 assert (public.pitacco_local_service_financial_breakdown(s,day_br-1,day_br-1)->>'received_amount')::numeric=0, 'cashier assertion 39: (public.pitacco_local_service_financial_breakdown(s,day_br-1,day_br-1)->>''received_amount'')::numeric=0';
 assert (public.pitacco_local_service_financial_breakdown(s,day_br+1,day_br+1)->>'closed_count')::integer=0, 'cashier assertion 40: (public.pitacco_local_service_financial_breakdown(s,day_br+1,day_br+1)->>''closed_count'')::integer=0';
 begin perform public.pitacco_local_service_financial_breakdown(s,day_br,day_br-1);raise exception 'invalid report period accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_local_service_financial_breakdown('a7200000-0000-0000-0000-000000000002',day_br,day_br);raise exception 'cross-store report accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
 begin perform public.pitacco_local_service_financial_breakdown(s,day_br,day_br);raise exception 'waiter financial report accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
end $financial$;
reset role;
-- Create an active Flex contract for the already-created sales in this
-- isolated fixture, with one launch before midnight and one on the refund day.
do $flex_setup$
declare s uuid:='a7200000-0000-0000-0000-000000000001'; u uuid:='a7100000-0000-0000-0000-000000000001'; offer jsonb; day_br date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
 select x into strict offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,valid_from_at,terms,assigned_by) values(s,'2026-11-24-v4','free',day_br-14,(day_br-14)::timestamp at time zone 'America/Sao_Paulo',offer,u);
 update public.orders set created_at=(day_br-1)::timestamp at time zone 'America/Sao_Paulo' where store_id=s and request_id='a7600000-0000-0000-0000-000000000061';
end $flex_setup$;
insert into auth.users(id,email,email_confirmed_at) values('a7100000-0000-0000-0000-000000000003','refund-owner@example.invalid',now());
insert into pitacco_private.platform_owner(user_id,login_name_hash) values('a7100000-0000-0000-0000-000000000003',sha256(convert_to('refund-owner','UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
-- A prior partial refund blocks a second full outflow. Roll back only
-- the synthetic partial event so the normal full-refund regression follows.
do $mixed_cashier$
declare s uuid:='a7200000-0000-0000-0000-000000000001'; o uuid; t uuid;
begin
 select id into strict o from public.orders where store_id=s and request_id='a7600000-0000-0000-0000-000000000061';
 select tab_id into strict t from pitacco_private.local_service_tab_orders where store_id=s and order_id=o;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
 assert pitacco_private.local_refund_original_base(o,s,t)=2200, 'cashier assertion 41: pitacco_private.local_refund_original_base(o,s,t)=2200';
 assert (select balance=400 from public.pitacco_ingredients where id='a7700000-0000-0000-0000-000000000001'), 'cashier assertion 42: (select balance=400 from public.pitacco_ingredients where id=''a7700000-0000-0000-0000-000000000001'')';
 begin
  perform pitacco_private.record_verified_flex_partial_refund(o,'verified_cashier','cashier-mixed-fixture',now(),500,500,'Devolução parcial registrada');
  begin perform public.pitacco_local_service_record_refund(s,t,gen_random_uuid(),4972,'Não repetir devolução','',true);raise exception 'Duplicate outflow accepted' using errcode='P0002';exception when object_not_in_prerequisite_state then null;end;
  assert not exists(select 1 from pitacco_private.local_service_refunds where tab_id=t), 'cashier assertion 43: not exists(select 1 from pitacco_private.local_service_refunds where tab_id=t)';
  assert (select balance=400 from public.pitacco_ingredients where id='a7700000-0000-0000-0000-000000000001'), 'cashier assertion 44: (select balance=400 from public.pitacco_ingredients where id=''a7700000-0000-0000-0000-000000000001'')';
  raise exception 'Rollback isolated partial fixture' using errcode='P0011';
 exception when sqlstate 'P0011' then null;
 end;
 assert not exists(select 1 from pitacco_private.flex_partial_refund_sales where order_id=o), 'cashier assertion 45: not exists(select 1 from pitacco_private.flex_partial_refund_sales where order_id=o)';
end $mixed_cashier$;
-- Full externally completed refund: original receipts are never rewritten.
set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $refund$
declare s uuid:='a7200000-0000-0000-0000-000000000001'; day_br date:=(now() at time zone 'America/Sao_Paulo')::date; tab uuid; req uuid:=gen_random_uuid(); r jsonb;
begin
 tab:=(select (v->>'tab_id')::uuid from jsonb_array_elements(public.pitacco_local_service_history(s,day_br,day_br,0)->'rows') v where (v->>'settled_amount')::numeric=49.72);
 assert tab is not null, 'cashier assertion 46: tab is not null';
 assert public.pitacco_local_service_refund_status(s,tab)->>'status'='not_refunded', 'cashier assertion 47: public.pitacco_local_service_refund_status(s,tab)->>''status''=''not_refunded''';
 begin perform public.pitacco_local_service_record_refund(s,tab,req,4972,'Teste','CX-001',false);raise exception 'unconfirmed refund accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_local_service_record_refund(s,tab,req,4971,'Teste','CX-001',true);raise exception 'partial refund accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000002',true);
 begin perform public.pitacco_local_service_record_refund(s,tab,req,4972,'Teste','CX-001',true);raise exception 'waiter refund accepted' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
 r:=public.pitacco_local_service_record_refund(s,tab,req,4972,'Teste','CX-001',true);
 assert r->>'status'='refunded' and (r->>'amount')::numeric=49.72, 'cashier assertion 48: r->>''status''=''refunded'' and (r->>''amount'')::numeric=49.72';
 assert r=public.pitacco_local_service_record_refund(s,tab,req,4972,'Teste','CX-001',true), 'cashier assertion 49: r=public.pitacco_local_service_record_refund(s,tab,req,4972,''Teste'',''CX-001'',true)';
 assert r=public.pitacco_local_service_refund_status(s,tab), 'cashier assertion 50: r=public.pitacco_local_service_refund_status(s,tab)';
 begin perform public.pitacco_local_service_record_refund(s,tab,gen_random_uuid(),4972,'Teste','CX-001',true);raise exception 'duplicate refund accepted' using errcode='P0002';exception when object_not_in_prerequisite_state then null;end;
 begin perform public.pitacco_local_service_record_refund(s,tab,req,4972,'Alterado','CX-001',true);raise exception 'changed replay accepted' using errcode='P0002';exception when object_not_in_prerequisite_state then null;end;
 assert public.pitacco_local_service_financial_breakdown(s,day_br,day_br) @> '{"received_amount":71.72,"refund_count":1,"refund_amount":49.72,"net_received_amount":22}'::jsonb, 'cashier assertion 51: public.pitacco_local_service_financial_breakdown(s,day_br,day_br) @> ''{"received_amount":71.72,"refund_count":1,"refund_amount":49.72,"net_received_am';
end $refund$;
reset role;
do $refund$
declare s uuid:='a7200000-0000-0000-0000-000000000001';
begin
 assert (select count(*)=1 and sum(amount)=49.72 from pitacco_private.local_service_refunds where store_id=s), 'cashier assertion 52: (select count(*)=1 and sum(amount)=49.72 from pitacco_private.local_service_refunds where store_id=s)';
 assert (select balance=400 from public.pitacco_ingredients where id='a7700000-0000-0000-0000-000000000001'),'Financial refund must not restore prepared açaí';
 assert (select count(*)=3 from public.pitacco_stock_movements where store_id=s and order_id is not null and quantity=-200), 'cashier assertion 53: (select count(*)=3 from public.pitacco_stock_movements where store_id=s and order_id is not null and quantity=-200)';
 assert not exists(select 1 from public.pitacco_stock_movements where store_id=s and cancellation_beverage_return_id is not null), 'cashier assertion 54: not exists(select 1 from public.pitacco_stock_movements where store_id=s and cancellation_beverage_return_id is not null)';
 assert (select count(*)=3 from public.print_jobs where store_id=s),'Refund must not enqueue another original order print';
 assert (select count(*)=1 from public.operation_audit where store_id=s and action='local_service_refund_recorded'), 'cashier assertion 55: (select count(*)=1 from public.operation_audit where store_id=s and action=''local_service_refund_recorded'')';
 assert (select count(*)=3 and sum(amount)=71.72 from public.manual_payments where store_id=s), 'cashier assertion 56: (select count(*)=3 and sum(amount)=71.72 from public.manual_payments where store_id=s)';
 assert (select count(*)=3 and sum(amount)=71.72 from public.store_payment_receipts where store_id=s), 'cashier assertion 57: (select count(*)=3 and sum(amount)=71.72 from public.store_payment_receipts where store_id=s)';
 assert (select count(*)=3 and sum(gross)=71.72 from public.orders where store_id=s), 'cashier assertion 58: (select count(*)=3 and sum(gross)=71.72 from public.orders where store_id=s)';
 assert not has_table_privilege('authenticated','pitacco_private.local_service_refunds','insert'), 'cashier assertion 59: not has_table_privilege(''authenticated'',''pitacco_private.local_service_refunds'',''insert'')';
 -- Simulate a refund recorded on the following Brazilian calendar day.
 update pitacco_private.local_service_refunds set confirmed_at=(((now() at time zone 'America/Sao_Paulo')::date+1)::timestamp at time zone 'America/Sao_Paulo') where store_id=s;
end $refund$;
set local role authenticated;
select set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
do $refund$ declare s uuid:='a7200000-0000-0000-0000-000000000001'; day_br date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
 assert public.pitacco_local_service_financial_breakdown(s,day_br,day_br) @> '{"received_amount":71.72,"refund_amount":0,"net_received_amount":71.72}'::jsonb, 'cashier assertion 60: public.pitacco_local_service_financial_breakdown(s,day_br,day_br) @> ''{"received_amount":71.72,"refund_amount":0,"net_received_amount":71.72}''::jsonb';
 assert public.pitacco_local_service_financial_breakdown(s,day_br+1,day_br+1) @> '{"received_amount":0,"refund_amount":49.72,"net_received_amount":-49.72}'::jsonb, 'cashier assertion 61: public.pitacco_local_service_financial_breakdown(s,day_br+1,day_br+1) @> ''{"received_amount":0,"refund_amount":49.72,"net_received_amount":-49.72}''::j';
end $refund$;
reset role;
-- Internal review: the late launch remains chargeable; a same-day launch
-- is waived automatically and can be reinstated only by the platform owner.
do $flex_review$
declare s uuid:='a7200000-0000-0000-0000-000000000001'; r pitacco_private.flex_local_refund_reviews%rowtype; late pitacco_private.flex_local_refund_reviews%rowtype; receipt_value jsonb;
begin
 select * into strict r from pitacco_private.flex_local_refund_reviews where store_id=s and same_day;
 select * into strict late from pitacco_private.flex_local_refund_reviews where store_id=s and not same_day;
 assert r.decision='auto_waived' and late.decision='charge' and r.reason='Teste' and late.reason='Teste', 'cashier assertion 62: r.decision=''auto_waived'' and late.decision=''charge'' and r.reason=''Teste'' and late.reason=''Teste''';
 assert r.product_cents=2200 and late.product_cents=2200, 'cashier assertion 63: r.product_cents=2200 and late.product_cents=2200';
 select receipt into receipt_value from public.orders where id=r.order_id;
 assert pitacco_private.flex_reviewed_local_base(r.order_id,'proprio',receipt_value,r.contract_id,r.period_end)=0, 'cashier assertion 64: pitacco_private.flex_reviewed_local_base(r.order_id,''proprio'',receipt_value,r.contract_id,r.period_end)=0';
 assert pitacco_private.flex_reviewed_local_base(late.order_id,'proprio',receipt_value,late.contract_id,late.period_end)=2200, 'cashier assertion 65: pitacco_private.flex_reviewed_local_base(late.order_id,''proprio'',receipt_value,late.contract_id,late.period_end)=2200';
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000001',true);
 begin perform public.pitacco_owner_flex_refund_reviews(s,0);raise exception 'merchant read internal review' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_owner_decide_flex_refund(r.order_id,'charge','Teste');raise exception 'merchant changed internal review' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub','a7100000-0000-0000-0000-000000000003',true);
 perform set_config('request.jwt.claims','{"aal":"aal1"}',true);
 begin perform public.pitacco_owner_decide_flex_refund(r.order_id,'charge','Teste');raise exception 'MFA bypass' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claims','{"aal":"aal2"}',true);
 assert jsonb_array_length(public.pitacco_owner_flex_refund_reviews(s,0)->'rows')=2, 'cashier assertion 66: jsonb_array_length(public.pitacco_owner_flex_refund_reviews(s,0)->''rows'')=2';
 begin perform public.pitacco_owner_decide_flex_refund(late.order_id,'waived','Teste');raise exception 'late waiver accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 perform public.pitacco_owner_decide_flex_refund(r.order_id,'charge','Teste revisão');
 assert pitacco_private.flex_reviewed_local_base(r.order_id,'proprio',receipt_value,r.contract_id,r.period_end)=2200, 'cashier assertion 67: pitacco_private.flex_reviewed_local_base(r.order_id,''proprio'',receipt_value,r.contract_id,r.period_end)=2200';
 perform public.pitacco_owner_decide_flex_refund(r.order_id,'waived','Teste revisão final');
 assert not exists(select 1 from public.operation_audit where store_id=s and action in ('flex_refund_reviewed','flex_partial_refund_reviewed')), 'Owner decisions must not appear in merchant audit';
 assert (select count(*)=2 from pitacco_private.subscription_admin_audit a where a.store_id=s and a.action='flex_refund_reviewed' and a.details->>'order_id'=r.order_id::text), 'Both decisions must remain in private audit';
 assert not has_table_privilege('authenticated','pitacco_private.subscription_admin_audit','select'), 'Merchant role cannot read private audit';
 assert not has_table_privilege('authenticated','pitacco_private.subscription_admin_audit','insert'), 'Merchant role cannot write private audit';
 assert pitacco_private.flex_reviewed_local_base(r.order_id,'proprio',receipt_value,r.contract_id,r.period_end)=0, 'cashier assertion 68: pitacco_private.flex_reviewed_local_base(r.order_id,''proprio'',receipt_value,r.contract_id,r.period_end)=0';
end $flex_review$;
rollback;

-- Generic own-order reversals: capture original base and existing audit reason.
begin;
do $generic_flex$
declare s uuid; u uuid:=gen_random_uuid(); owner_id uuid:=gen_random_uuid(); c uuid; offer jsonb; today_br date:=(now() at time zone 'America/Sao_Paulo')::date; day0 timestamptz:=today_br::timestamp at time zone 'America/Sao_Paulo'; late uuid; same uuid; unpaid uuid; returned uuid; r jsonb; old_period date; expected_base bigint;
begin
 insert into auth.users(id,email,email_confirmed_at) values(u,'generic-flex-manager@example.invalid',now()),(owner_id,'generic-flex-owner@example.invalid',now());
 insert into public.stores(name) values('Generic Flex reversal fixture') returning id into s;
 insert into public.store_members(store_id,user_id,role) values(s,u,'gestor');
 insert into pitacco_private.platform_owner(user_id,login_name_hash) values(owner_id,sha256(convert_to(owner_id::text,'UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
 select x into strict offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,valid_from_at,terms,assigned_by) values(s,'2026-11-24-v4','free',today_br-14,(today_br-14)::timestamp at time zone 'America/Sao_Paulo',offer,u) returning id into c;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values(s,'Delivery próprio',100,'accepted','proprio','ready',day0-interval '1 hour','{"subtotal":100,"discount":0,"payment_status":"paid"}') returning id into late;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values(s,'Delivery próprio',50,'accepted','proprio','ready',day0,'{"subtotal":50,"discount":0,"payment_status":"paid"}') returning id into same;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values(s,'Delivery próprio',70,'accepted','proprio','ready',day0,'{"subtotal":70,"discount":0,"payment_status":"pending"}') returning id into unpaid;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values(s,'Delivery próprio',30,'accepted','proprio','completed',day0,'{"subtotal":30,"discount":0,"payment_status":"paid"}') returning id into returned;
 perform set_config('request.jwt.claim.sub',u::text,true);
 perform public.pitacco_cancel_active_order(late,'Cancelamento tardio');
 perform public.pitacco_cancel_active_order(same,'Cancelamento no dia');
 perform public.pitacco_cancel_active_order(unpaid,'Não houve pagamento');
 update public.orders set receipt=receipt||'{"payment_status":"refunded","refund_reason":"Devolução ao cliente"}'::jsonb where id=returned;
 assert (select count(*)=3 from pitacco_private.flex_local_refund_reviews where store_id=s), 'cashier assertion 69: (select count(*)=3 from pitacco_private.flex_local_refund_reviews where store_id=s)';
 assert (select decision='charge' and product_cents=10000 and reason='Cancelamento tardio' and event_kind='order_cancelled' and not same_day from pitacco_private.flex_local_refund_reviews where order_id=late), 'cashier assertion 70: (select decision=''charge'' and product_cents=10000 and reason=''Cancelamento tardio'' and event_kind=''order_cancelled'' and not same_day from pitacco_priv';
 assert (select decision='auto_waived' and product_cents=5000 and reason='Cancelamento no dia' and same_day from pitacco_private.flex_local_refund_reviews where order_id=same), 'cashier assertion 71: (select decision=''auto_waived'' and product_cents=5000 and reason=''Cancelamento no dia'' and same_day from pitacco_private.flex_local_refund_reviews whe';
 assert (select decision='auto_waived' and event_kind='order_refunded' and reason='Devolução ao cliente' from pitacco_private.flex_local_refund_reviews where order_id=returned), 'cashier assertion 72: (select decision=''auto_waived'' and event_kind=''order_refunded'' and reason=''Devolução ao cliente'' from pitacco_private.flex_local_refund_reviews where ';
 assert not exists(select 1 from pitacco_private.flex_local_refund_reviews where order_id=unpaid), 'cashier assertion 73: not exists(select 1 from pitacco_private.flex_local_refund_reviews where order_id=unpaid)';
 -- Mutable order fields cannot change the protected original snapshot.
 update public.orders set receipt=receipt||'{"subtotal":1,"discount":0}'::jsonb where id=late;
 r:=pitacco_private.commercial_amount_calculate(s,today_br-1);
 assert (r->>'base_cents')::bigint=10000, 'cashier assertion 74: (r->>''base_cents'')::bigint=10000';
 old_period:=(r->>'period_end_exclusive')::date;
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 perform set_config('request.jwt.claims','{"aal":"aal2"}',true);
 perform public.pitacco_owner_decide_flex_refund(same,'charge','Conferência interna');
 r:=pitacco_private.commercial_amount_calculate(s,today_br);
 expected_base:=5000+case when (r->>'period_end_exclusive')::date=old_period then 10000 else 0 end;
 assert (r->>'base_cents')::bigint=expected_base, 'cashier assertion 75: (r->>''base_cents'')::bigint=expected_base';
 perform public.pitacco_owner_decide_flex_refund(same,'waived','Conferência concluída');
 assert (pitacco_private.commercial_amount_calculate(s,today_br)->>'base_cents')::bigint=expected_base-5000, 'cashier assertion 76: (pitacco_private.commercial_amount_calculate(s,today_br)->>''base_cents'')::bigint=expected_base-5000';
end $generic_flex$;
rollback;

-- Issued invoice: post-issuance decisions change only the signed difference.
begin;
do $issued_review$
declare s uuid; u uuid:=gen_random_uuid(); c uuid; inv uuid; offer jsonb; wed date; sale_day timestamptz; a uuid; b uuid; j jsonb; target uuid; target2 uuid;
begin
 insert into auth.users(id,email,email_confirmed_at) values(u,'issued-flex-review@example.invalid',now());
 insert into public.stores(name) values('Issued Flex adjustment fixture') returning id into s;
 insert into pitacco_private.platform_owner(user_id,login_name_hash) values(u,sha256(convert_to(u::text,'UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
 select x into strict offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 wed:=(now() at time zone 'America/Sao_Paulo')::date-((extract(isodow from now() at time zone 'America/Sao_Paulo')::int-3+7)%7);
 wed:=wed-14;
 sale_day:=(wed-1)::timestamp at time zone 'America/Sao_Paulo';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,valid_from_at,terms,assigned_by) values(s,'2026-11-24-v4','free',wed-14,(wed-14)::timestamp at time zone 'America/Sao_Paulo',offer,u) returning id into c;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values(s,'Delivery próprio',100,'accepted','proprio','completed',sale_day,'{"subtotal":100,"discount":0}') ;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values(s,'Delivery próprio',50,'cancelled','proprio','completed',sale_day,'{"subtotal":50,"discount":0}') returning id into a;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values(s,'Delivery próprio',0.25,'cancelled','proprio','completed',sale_day,'{"subtotal":0.25,"discount":0}') returning id into b;
 insert into pitacco_private.flex_local_refund_reviews(order_id,store_id,contract_id,sale_at,refund_at,period_end,product_cents,same_day,reason,decision,event_kind) values
 (a,s,c,sale_day,sale_day+interval '1 hour',wed,5000,true,'Fixture','auto_waived','order_cancelled'),
 (b,s,c,sale_day,sale_day+interval '1 hour',wed,25,true,'Fixture','auto_waived','order_cancelled');
 perform pitacco_private.refresh_flex_commission_closings();
 assert (select amount_cents=200 from pitacco_private.commercial_closings where contract_id=c and period_end=wed), 'cashier assertion 77: (select amount_cents=200 from pitacco_private.commercial_closings where contract_id=c and period_end=wed)';
 insert into pitacco_private.commercial_invoices(contract_id,kind,period_end,amount_cents,due_at,grace_until)
 select contract_id,kind,period_end,amount_cents,due_at,grace_until from pitacco_private.commercial_closings where contract_id=c and period_end=wed returning id into inv;
 assert (select base_cents=10000 and invoice_cents=200 from pitacco_private.flex_invoice_review_baselines where invoice_id=inv), 'cashier assertion 78: (select base_cents=10000 and invoice_cents=200 from pitacco_private.flex_invoice_review_baselines where invoice_id=inv)';
 assert (select count(*)=2 from pitacco_private.flex_invoice_review_items where invoice_id=inv), 'cashier assertion 79: (select count(*)=2 from pitacco_private.flex_invoice_review_items where invoice_id=inv)';
 perform set_config('request.jwt.claim.sub',u::text,true);
 perform set_config('request.jwt.claims','{"aal":"aal2"}',true);
 perform public.pitacco_owner_decide_flex_refund(a,'charge','Restabelecer comissão');
 assert (select delta_cents=100 and state='pending_reconciliation' from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv), 'cashier assertion 80: (select delta_cents=100 and state=''pending_reconciliation'' from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv)';
 perform public.pitacco_owner_decide_flex_refund(a,'charge','Restabelecer comissão');
 assert (select count(*)=1 and max(delta_cents)=100 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv), 'cashier assertion 81: (select count(*)=1 and max(delta_cents)=100 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv)';
 perform public.pitacco_owner_decide_flex_refund(b,'charge','Revisão com arredondamento');
 assert (select delta_cents=101 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv), 'cashier assertion 82: (select delta_cents=101 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv)';
 perform pitacco_private.refresh_flex_commission_closings();
 assert (select amount_cents=200 from pitacco_private.commercial_invoices where id=inv), 'cashier assertion 83: (select amount_cents=200 from pitacco_private.commercial_invoices where id=inv)';
 assert (select amount_cents=200 from pitacco_private.commercial_closings where contract_id=c and period_end=wed), 'cashier assertion 84: (select amount_cents=200 from pitacco_private.commercial_closings where contract_id=c and period_end=wed)';
 assert (pitacco_private.commercial_amount_calculate(s,wed-1)->>'commission_cents')::bigint=200, 'cashier assertion 85: (pitacco_private.commercial_amount_calculate(s,wed-1)->>''commission_cents'')::bigint=200';
 perform public.pitacco_owner_decide_flex_refund(a,'waived','Abatimento confirmado');
 assert (select delta_cents=1 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv), 'cashier assertion 86: (select delta_cents=1 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv)';
 perform public.pitacco_owner_decide_flex_refund(b,'waived','Abatimento confirmado');
 assert (select delta_cents=0 and state='no_difference' from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv), 'cashier assertion 87: (select delta_cents=0 and state=''no_difference'' from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv)';
 assert (select count(*)=1 from pitacco_private.commercial_invoices where contract_id=c and period_end=wed), 'cashier assertion 88: (select count(*)=1 from pitacco_private.commercial_invoices where contract_id=c and period_end=wed)';
 assert not has_table_privilege('authenticated','pitacco_private.flex_invoice_review_adjustments','insert'), 'cashier assertion 89: not has_table_privilege(''authenticated'',''pitacco_private.flex_invoice_review_adjustments'',''insert'')';

 -- Simulate decisions recorded before the subsequent Wednesday cutoffs.
 -- Original cycle remains at 2%; new cycles use 3% and 4%.
 insert into pitacco_private.flex_rate_history(store_id,effective_from,rate_bps,actor_id,reason) values
 (s,wed,300,u,'Taxa do ciclo seguinte'),(s,wed+7,400,u,'Taxa do terceiro ciclo');
 perform public.pitacco_owner_decide_flex_refund(a,'charge','Revisão para próxima fatura');
 update pitacco_private.flex_invoice_review_adjustments set updated_at=(wed+1)::timestamp at time zone 'America/Sao_Paulo' where invoice_id=inv;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt)
 values(s,'Delivery próprio',100,'accepted','proprio','completed',(wed+1)::timestamp at time zone 'America/Sao_Paulo','{"subtotal":100,"discount":0}');
 perform pitacco_private.refresh_flex_commission_closings();
 insert into pitacco_private.commercial_invoices(contract_id,kind,period_end,amount_cents,due_at,grace_until)
 select contract_id,kind,period_end,amount_cents,due_at,grace_until from pitacco_private.commercial_closings where contract_id=c and period_end=wed+7 returning id into target;
 assert (select amount_cents=400 from pitacco_private.commercial_invoices where id=target), 'cashier assertion 90: (select amount_cents=400 from pitacco_private.commercial_invoices where id=target)';
 assert (select amount_cents=100 from pitacco_private.flex_invoice_adjustment_applications where source_invoice_id=inv and target_invoice_id=target), 'cashier assertion 91: (select amount_cents=100 from pitacco_private.flex_invoice_adjustment_applications where source_invoice_id=inv and target_invoice_id=target)';
 assert (select invoice_cents=300 and rate_bps=300 from pitacco_private.flex_invoice_review_baselines where invoice_id=target), 'cashier assertion 92: (select invoice_cents=300 and rate_bps=300 from pitacco_private.flex_invoice_review_baselines where invoice_id=target)';
 perform pitacco_private.refresh_flex_commission_closings();
 assert (select amount_cents=400 from pitacco_private.commercial_closings where contract_id=c and period_end=wed+7), 'cashier assertion 93: (select amount_cents=400 from pitacco_private.commercial_closings where contract_id=c and period_end=wed+7)';
 insert into pitacco_private.commercial_invoices(contract_id,kind,period_end,amount_cents,due_at,grace_until)
 select contract_id,kind,period_end,amount_cents,due_at,grace_until from pitacco_private.commercial_closings where contract_id=c and period_end=wed+7
 on conflict(contract_id,kind,period_end) do nothing;
 assert (select count(*)=1 from pitacco_private.flex_invoice_adjustment_applications where source_invoice_id=inv), 'cashier assertion 94: (select count(*)=1 from pitacco_private.flex_invoice_adjustment_applications where source_invoice_id=inv)';
 perform public.pitacco_owner_decide_flex_refund(a,'waived','Reversão depois da cobrança');
 update pitacco_private.flex_invoice_review_adjustments set updated_at=(wed+8)::timestamp at time zone 'America/Sao_Paulo' where invoice_id=inv;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt)
 values(s,'Delivery próprio',100,'accepted','proprio','completed',(wed+8)::timestamp at time zone 'America/Sao_Paulo','{"subtotal":100,"discount":0}');
 perform pitacco_private.refresh_flex_commission_closings();
 insert into pitacco_private.commercial_invoices(contract_id,kind,period_end,amount_cents,due_at,grace_until)
 select contract_id,kind,period_end,amount_cents,due_at,grace_until from pitacco_private.commercial_closings where contract_id=c and period_end=wed+14 returning id into target2;
 assert (select amount_cents=300 from pitacco_private.commercial_invoices where id=target2), 'cashier assertion 95: (select amount_cents=300 from pitacco_private.commercial_invoices where id=target2)';
 assert (select amount_cents=-100 from pitacco_private.flex_invoice_adjustment_applications where source_invoice_id=inv and target_invoice_id=target2), 'cashier assertion 96: (select amount_cents=-100 from pitacco_private.flex_invoice_adjustment_applications where source_invoice_id=inv and target_invoice_id=target2)';
 assert (select sum(amount_cents)=0 from pitacco_private.flex_invoice_adjustment_applications where source_invoice_id=inv), 'cashier assertion 97: (select sum(amount_cents)=0 from pitacco_private.flex_invoice_adjustment_applications where source_invoice_id=inv)';
 assert (select amount_cents=400 from pitacco_private.commercial_invoices where id=target), 'cashier assertion 98: (select amount_cents=400 from pitacco_private.commercial_invoices where id=target)';
 assert (select amount_cents=200 from pitacco_private.commercial_invoices where id=inv), 'cashier assertion 99: (select amount_cents=200 from pitacco_private.commercial_invoices where id=inv)';
 assert (select rate_bps=200 and invoice_cents=200 from pitacco_private.flex_invoice_review_baselines where invoice_id=inv),'Original invoice snapshot stays at 2 percent';
 assert (select rate_bps=400 and invoice_cents=400 from pitacco_private.flex_invoice_review_baselines where invoice_id=target2),'Credit is separate from 4 percent base';
 assert not has_table_privilege('authenticated','pitacco_private.flex_invoice_adjustment_applications','insert'), 'cashier assertion 100: not has_table_privilege(''authenticated'',''pitacco_private.flex_invoice_adjustment_applications'',''insert'')';
end $issued_review$;
rollback;

-- Indicator cohort: same denominator and numerator, no order double count,
-- no merchant access, no historical/test orders or Fixo contamination.
begin;
do $flex_indicators$
declare s uuid; f uuid; u uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); c uuid; offer jsonb; fixed_offer jsonb; today_br date:=(now() at time zone 'America/Sao_Paulo')::date; sale_day timestamptz; period_end_value date; o uuid; j jsonb; row_value jsonb; n integer;
begin
 insert into auth.users(id,email,email_confirmed_at) values(u,'flex-indicator-owner@example.invalid',now()),(manager_id,'flex-indicator-manager@example.invalid',now());
 insert into pitacco_private.platform_owner(user_id,login_name_hash) values(u,sha256(convert_to(u::text,'UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
 insert into public.stores(name) values('Flex indicators fixture') returning id into s;
 insert into public.stores(name) values('Fixo indicators exclusion') returning id into f;
 insert into public.store_members(store_id,user_id,role) values(s,manager_id,'gestor');
 select x into strict offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 select x into strict fixed_offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='complete';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,valid_from_at,terms,assigned_by) values(s,'2026-11-24-v4','free',today_br-100,(today_br-100)::timestamp at time zone 'America/Sao_Paulo',offer,u) returning id into c;
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,valid_from_at,terms,assigned_by) values(f,'2026-11-24-v4','complete',today_br-100,(today_br-100)::timestamp at time zone 'America/Sao_Paulo',fixed_offer,u);
 sale_day:=(today_br-1)::timestamp at time zone 'America/Sao_Paulo';
 period_end_value:=(today_br-1)-((extract(isodow from today_br-1)::int-3+7)%7)+7;
 for n in 1..10 loop
  insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt)
  values(s,'Delivery próprio',50,case when n<=5 then 'cancelled' else 'accepted' end,'proprio','completed',sale_day,'{"subtotal":50,"discount":0}') returning id into o;
  if n<=5 then
   insert into pitacco_private.flex_local_refund_reviews(order_id,store_id,contract_id,sale_at,refund_at,period_end,product_cents,same_day,reason,decision,event_kind)
   values(o,s,c,sale_day,case when n<=2 then sale_day+interval '1 hour' else now() end,period_end_value,case when n=5 then null else 5000 end,n<=2,'Fixture',case when n<=2 then 'auto_waived' else 'charge' end,'order_cancelled');
  end if;
 end loop;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values
 (s,'Delivery próprio',50,'accepted','proprio','completed',sale_day,'{"subtotal":50,"discount":0,"is_test":true}'),
 (s,'Delivery próprio',50,'accepted','proprio','completed',sale_day-interval '40 days','{"subtotal":50,"discount":0}'),
 (f,'Delivery próprio',50,'accepted','proprio','completed',sale_day,'{"subtotal":50,"discount":0}');
 perform set_config('request.jwt.claim.sub',manager_id::text,true);
 begin perform public.pitacco_owner_flex_reversal_indicators(s,30,0);raise exception 'Merchant must not access internal indicators';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',u::text,true);
 j:=public.pitacco_owner_flex_reversal_indicators(s,30,0);
 row_value:=j->'rows'->0;
 assert (j->>'store_count')::int=1 and (j->>'attention_count')::int=1, 'cashier assertion 101: (j->>''store_count'')::int=1 and (j->>''attention_count'')::int=1';
 assert (row_value->>'order_count')::int=10 and (row_value->>'reversal_count')::int=5, 'cashier assertion 102: (row_value->>''order_count'')::int=10 and (row_value->>''reversal_count'')::int=5';
 assert (row_value->>'reversal_percent')::numeric=50, 'cashier assertion 103: (row_value->>''reversal_percent'')::numeric=50';
 assert (row_value->>'same_day_count')::int=2 and (row_value->>'late_count')::int=3, 'cashier assertion 104: (row_value->>''same_day_count'')::int=2 and (row_value->>''late_count'')::int=3';
 assert (row_value->>'pending_review_count')::int=2 and (row_value->>'unknown_base_count')::int=1, 'cashier assertion 105: (row_value->>''pending_review_count'')::int=2 and (row_value->>''unknown_base_count'')::int=1';
 assert (row_value->>'reversed_product_cents')::bigint=20000 and (row_value->>'waived_product_cents')::bigint=10000, 'cashier assertion 106: (row_value->>''reversed_product_cents'')::bigint=20000 and (row_value->>''waived_product_cents'')::bigint=10000';
 assert (row_value->>'attention')::boolean, 'cashier assertion 107: (row_value->>''attention'')::boolean';
 assert (public.pitacco_owner_flex_reversal_indicators(f,30,0)->>'store_count')::int=0, 'cashier assertion 108: (public.pitacco_owner_flex_reversal_indicators(f,30,0)->>''store_count'')::int=0';
 assert (public.pitacco_owner_flex_reversal_indicators(s,90,0)->'rows'->0->>'order_count')::int=11, 'cashier assertion 109: (public.pitacco_owner_flex_reversal_indicators(s,90,0)->''rows''->0->>''order_count'')::int=11';
 assert jsonb_array_length(public.pitacco_owner_flex_reversal_indicators(s,30,1)->'rows')=0, 'cashier assertion 110: jsonb_array_length(public.pitacco_owner_flex_reversal_indicators(s,30,1)->''rows'')=0';
 begin perform public.pitacco_owner_flex_reversal_indicators(s,31,0);raise exception 'Unsupported period accepted';exception when invalid_parameter_value then null;end;
end $flex_indicators$;
rollback;

-- Partial refunds: original product base, event-level idempotency and calendar
-- eligibility, frozen weekly billing, and no merchant-callable evidence writer.
begin;
do $flex_partial$
declare s uuid; u uuid:=gen_random_uuid(); m uuid:=gen_random_uuid(); c uuid; offer jsonb; today_br date:=(now() at time zone 'America/Sao_Paulo')::date; sold timestamptz; refunded timestamptz; o uuid; e uuid; later uuid; unknown_id uuid; j jsonb; x jsonb; wed date; inv uuid; full_order uuid;
begin
 insert into auth.users(id,email,email_confirmed_at) values(u,'partial-owner@example.invalid',now()),(m,'partial-manager@example.invalid',now());
 insert into pitacco_private.platform_owner(user_id,login_name_hash) values(u,sha256(convert_to(u::text,'UTF8'))) on conflict(singleton) do update set user_id=excluded.user_id;
 insert into public.stores(name) values('Partial refund fixture') returning id into s;
 insert into public.store_members(store_id,user_id,role) values(s,m,'gestor');
 select x.value into strict offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x.value->>'code'='free';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,valid_from_at,terms,assigned_by) values(s,'2026-11-24-v4','free',today_br-14,(today_br-14)::timestamp at time zone 'America/Sao_Paulo',offer,u) returning id into c;
 wed:=today_br-((extract(isodow from today_br)::int-3+7)%7);
 sold:=(wed-1)::timestamp at time zone 'America/Sao_Paulo'; refunded:=sold+interval '1 hour';
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values(s,'Delivery próprio',110,'accepted','proprio','completed',sold,'{"subtotal":100,"discount":0,"delivery_fee":10,"payment_status":"paid"}') returning id into o;
 insert into public.store_payment_receipts(order_id,store_id,amount,recorded_at) values(o,s,110,sold);
 e:=pitacco_private.record_verified_flex_partial_refund(o,'verified_provider','partial-test-1',refunded,3000,2500,'Item devolvido');
 assert e=pitacco_private.record_verified_flex_partial_refund(o,'verified_provider','partial-test-1',refunded,3000,2500,'Item devolvido'), 'cashier assertion 111: e=pitacco_private.record_verified_flex_partial_refund(o,''verified_provider'',''partial-test-1'',refunded,3000,2500,''Item devolvido'')';
 begin perform pitacco_private.record_verified_flex_partial_refund(o,'verified_provider','partial-test-1',refunded,3001,2500,'Item devolvido');raise exception 'Changed replay accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 later:=pitacco_private.record_verified_flex_partial_refund(o,'verified_provider','partial-test-2',now(),2000,2000,'Devolução tardia');
 unknown_id:=pitacco_private.record_verified_flex_partial_refund(o,'verified_provider','partial-test-3',refunded,500,null,'Sem alocação');
 assert (select count(*)=3 from pitacco_private.flex_partial_refund_events where order_id=o), 'cashier assertion 112: (select count(*)=3 from pitacco_private.flex_partial_refund_events where order_id=o)';
 assert (select decision='charge' from pitacco_private.flex_partial_refund_events where id=later), 'cashier assertion 113: (select decision=''charge'' from pitacco_private.flex_partial_refund_events where id=later)';
 assert (select decision='unresolved' from pitacco_private.flex_partial_refund_events where id=unknown_id), 'cashier assertion 114: (select decision=''unresolved'' from pitacco_private.flex_partial_refund_events where id=unknown_id)';
 begin perform pitacco_private.record_verified_flex_partial_refund(o,'verified_provider','partial-test-4',now(),5500,5500,'Excesso');raise exception 'Excess accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 perform set_config('request.jwt.claim.sub',m::text,true);
 begin perform public.pitacco_owner_flex_partial_refunds(s,0);raise exception 'Merchant accessed review' using errcode='P0002';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',u::text,true);
 perform set_config('request.jwt.claims','{"aal":"aal2"}',true);
 j:=public.pitacco_owner_flex_partial_refunds(s,0);
 assert jsonb_array_length(j->'rows')=3, 'cashier assertion 115: jsonb_array_length(j->''rows'')=3';
 assert (select bool_and((v->>'candidate_product_base_cents')::bigint=7500) from jsonb_array_elements(j->'rows') v), 'cashier assertion 116: (select bool_and((v->>''candidate_product_base_cents'')::bigint=7500) from jsonb_array_elements(j->''rows'') v)';
 assert (pitacco_private.commercial_amount_calculate(s,wed-1)->>'base_cents')::bigint=7500, 'cashier assertion 117: (pitacco_private.commercial_amount_calculate(s,wed-1)->>''base_cents'')::bigint=7500';
 assert (pitacco_private.commercial_amount_calculate(s,wed-1)->>'commission_cents')::bigint=150, 'cashier assertion 118: (pitacco_private.commercial_amount_calculate(s,wed-1)->>''commission_cents'')::bigint=150';
 begin perform public.pitacco_owner_decide_flex_partial_refund(later,'waived','Não elegível');raise exception 'Late waiver accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 begin perform public.pitacco_owner_decide_flex_partial_refund(unknown_id,'waived','Não elegível');raise exception 'Unknown waiver accepted' using errcode='P0002';exception when invalid_parameter_value then null;end;
 perform public.pitacco_owner_decide_flex_partial_refund(e,'charge','Manter comissão');
 assert not exists(select 1 from public.operation_audit where store_id=s and action='flex_partial_refund_reviewed'), 'Partial decisions must not appear in merchant audit';
 assert exists(select 1 from pitacco_private.subscription_admin_audit a where a.store_id=s and a.action='flex_partial_refund_reviewed' and a.details->>'event_id'=e::text), 'Partial decision must have private audit record';
 j:=public.pitacco_owner_flex_partial_refunds(s,0);
 assert (select bool_and((v->>'candidate_product_base_cents')::bigint=10000) from jsonb_array_elements(j->'rows') v), 'cashier assertion 119: (select bool_and((v->>''candidate_product_base_cents'')::bigint=10000) from jsonb_array_elements(j->''rows'') v)';
 assert (pitacco_private.commercial_amount_calculate(s,wed-1)->>'commission_cents')::bigint=200, 'cashier assertion 120: (pitacco_private.commercial_amount_calculate(s,wed-1)->>''commission_cents'')::bigint=200';
 perform public.pitacco_owner_decide_flex_partial_refund(e,'waived','Confirmar revisão');
 -- A separate fully reversed order shares the same invoice and delta ledger.
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values(s,'Delivery próprio',50,'cancelled','proprio','completed',sold,'{"subtotal":50,"discount":0}') returning id into full_order;
 insert into pitacco_private.flex_local_refund_reviews(order_id,store_id,contract_id,sale_at,refund_at,period_end,product_cents,same_day,reason,decision,event_kind)
 values(full_order,s,c,sold,refunded,wed,5000,true,'Fixture integral','auto_waived','order_cancelled');
 perform pitacco_private.refresh_flex_commission_closings();
 assert (select amount_cents=150 from pitacco_private.commercial_closings where contract_id=c and period_end=wed), 'cashier assertion 121: (select amount_cents=150 from pitacco_private.commercial_closings where contract_id=c and period_end=wed)';
 insert into pitacco_private.commercial_invoices(contract_id,kind,period_end,amount_cents,due_at,grace_until)
 select contract_id,kind,period_end,amount_cents,due_at,grace_until from pitacco_private.commercial_closings where contract_id=c and period_end=wed returning id into inv;
 assert (select count(*)=3 and sum(original_waived_cents)=2500 from pitacco_private.flex_partial_invoice_items where invoice_id=inv), 'cashier assertion 122: (select count(*)=3 and sum(original_waived_cents)=2500 from pitacco_private.flex_partial_invoice_items where invoice_id=inv)';
 perform public.pitacco_owner_decide_flex_partial_refund(e,'charge','Restabelecer depois da emissão');
 assert (select delta_cents=50 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv), 'cashier assertion 123: (select delta_cents=50 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv)';
 assert (pitacco_private.commercial_amount_calculate(s,wed-1)->>'commission_cents')::bigint=150, 'cashier assertion 124: (pitacco_private.commercial_amount_calculate(s,wed-1)->>''commission_cents'')::bigint=150';
 perform pitacco_private.refresh_flex_commission_closings();
 assert (select amount_cents=150 from pitacco_private.commercial_closings where contract_id=c and period_end=wed), 'cashier assertion 125: (select amount_cents=150 from pitacco_private.commercial_closings where contract_id=c and period_end=wed)';
 perform public.pitacco_owner_decide_flex_refund(full_order,'charge','Revisão integral');
 assert (select delta_cents=150 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv), 'cashier assertion 126: (select delta_cents=150 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv)';
 perform public.pitacco_owner_decide_flex_partial_refund(e,'waived','Reverter decisão');
 assert (select delta_cents=100 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv), 'cashier assertion 127: (select delta_cents=100 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv)';
 perform public.pitacco_owner_decide_flex_refund(full_order,'waived','Reverter integral');
 assert (select delta_cents=0 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv), 'cashier assertion 128: (select delta_cents=0 from pitacco_private.flex_invoice_review_adjustments where invoice_id=inv)';
 assert (select amount_cents=150 from pitacco_private.commercial_invoices where id=inv), 'cashier assertion 129: (select amount_cents=150 from pitacco_private.commercial_invoices where id=inv)';
 assert not has_function_privilege('authenticated','pitacco_private.record_verified_flex_partial_refund(uuid,text,text,timestamptz,bigint,bigint,text)','execute'), 'cashier assertion 130: not has_function_privilege(''authenticated'',''pitacco_private.record_verified_flex_partial_refund(uuid,text,text,timestamptz,bigint,bigint,text)'',''execu';
 assert not has_table_privilege('authenticated','pitacco_private.flex_partial_refund_events','insert'), 'cashier assertion 131: not has_table_privilege(''authenticated'',''pitacco_private.flex_partial_refund_events'',''insert'')';
 assert (select gross=110 from public.orders where id=o), 'cashier assertion 132: (select gross=110 from public.orders where id=o)';
 assert (select sum(amount)=110 from public.store_payment_receipts where order_id=o), 'cashier assertion 133: (select sum(amount)=110 from public.store_payment_receipts where order_id=o)';
end $flex_partial$;
rollback;

-- Marketplace cancellations are NOT part of the own-order anti-abuse policy,
-- regardless of who delivers the order or the time of cancellation.
begin;
do $flex_marketplace_scope$
declare s uuid; u uuid:=gen_random_uuid(); c uuid; offer jsonb; today_br date:=(now() at time zone 'America/Sao_Paulo')::date; o uuid; sale_at_value timestamptz; p jsonb;
begin
 assert pitacco_private.flex_own_reversal_source('proprio'), 'cashier assertion 134: pitacco_private.flex_own_reversal_source(''proprio'')';
 assert not pitacco_private.flex_own_reversal_source('ifood'), 'cashier assertion 135: not pitacco_private.flex_own_reversal_source(''ifood'')';
 assert not pitacco_private.flex_own_reversal_source('99food'), 'cashier assertion 136: not pitacco_private.flex_own_reversal_source(''99food'')';
 assert not pitacco_private.flex_own_reversal_source('99 Food'), 'cashier assertion 137: not pitacco_private.flex_own_reversal_source(''99 Food'')';
 assert not pitacco_private.flex_own_reversal_source('keeta'), 'cashier assertion 138: not pitacco_private.flex_own_reversal_source(''keeta'')';
 assert not pitacco_private.flex_own_reversal_source(null), 'cashier assertion 139: not pitacco_private.flex_own_reversal_source(null)';
 assert not has_function_privilege('authenticated','pitacco_private.flex_own_reversal_source(text)','execute'), 'cashier assertion 140: not has_function_privilege(''authenticated'',''pitacco_private.flex_own_reversal_source(text)'',''execute'')';
 insert into auth.users(id,email) values(u,'marketplace-flex-scope@example.invalid');
 insert into public.stores(name) values('Marketplace exclusion fixture') returning id into s;
 select x into strict offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,valid_from_at,terms,assigned_by) values(s,'2026-11-24-v4','free',today_br-14,(today_br-14)::timestamp at time zone 'America/Sao_Paulo',offer,u) returning id into c;
 sale_at_value:=(today_br-1)::timestamp at time zone 'America/Sao_Paulo';
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values(s,'iFood',100,'accepted','ifood','completed',sale_at_value,'{"subtotal":100,"discount":0,"payment_status":"paid","logistics":"loja"}') returning id into o;
 update public.orders set status='cancelled' where id=o;
 assert not exists(select 1 from pitacco_private.flex_local_refund_reviews where order_id=o), 'cashier assertion 141: not exists(select 1 from pitacco_private.flex_local_refund_reviews where order_id=o)';
 begin perform pitacco_private.record_verified_flex_partial_refund(o,'verified_provider','marketplace-exclusion',now(),1000,1000,'Estorno marketplace');raise exception 'Marketplace refund accepted by own policy' using errcode='P0002';exception when invalid_parameter_value then null;end;
 assert not exists(select 1 from pitacco_private.flex_partial_refund_sales where order_id=o), 'cashier assertion 142: not exists(select 1 from pitacco_private.flex_partial_refund_sales where order_id=o)';
 p:=pitacco_private.commercial_amount_calculate(s,today_br-1);
 assert (p->>'base_cents')::bigint=0 and (p->>'commission_cents')::bigint=0,'cancelled marketplace must not be restored to accrual';
 perform pitacco_private.refresh_flex_commission_closings();
 assert not exists(select 1 from pitacco_private.commercial_closings where contract_id=c and kind='commission' and amount_cents>0), 'cashier assertion 143: not exists(select 1 from pitacco_private.commercial_closings where contract_id=c and kind=''commission'' and amount_cents>0)';
end $flex_marketplace_scope$;
rollback;
