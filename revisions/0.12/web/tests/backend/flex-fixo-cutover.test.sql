begin;
do $test$
declare u uuid:=gen_random_uuid(); s uuid; c uuid; nc uuid; i uuid; wed date; cutoff timestamptz; offer jsonb; pending_id uuid;
begin
 insert into public.stores(name) values('VALIDACAO MIGRACAO TEMPORARIA') returning id into s;
 select x into offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v3' and x->>'code'='free';
 wed:=(now() at time zone 'America/Sao_Paulo')::date-((extract(isodow from now() at time zone 'America/Sao_Paulo')::int-3+7)%7);
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by) values(s,'2026-11-24-v3','free',wed-7,offer,u) returning id into c;
 select x into offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v3' and x->>'code'='complete';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by) values(s,'2026-11-24-v3','complete',(now() at time zone 'America/Sao_Paulo')::date,offer||jsonb_build_object('trial_days',0,'prepaid',true),u) returning id into nc;
 insert into pitacco_private.fixo_prepaid_state(contract_id,first_due_at,previous_flex_contract) values(nc,now(),c);
 i:=pitacco_private.ensure_fixo_prepaid_invoice(nc);
 assert i is not null,'migration invoice issued';
 assert (select valid_until_at is null from pitacco_private.commercial_contracts where id=c),'flex continues before payment';
 insert into pitacco_private.commercial_manual_payments(invoice_id,amount_cents,reference,verified_by,note) values(i,5990,'TEST-'||gen_random_uuid(),u,'Teste migração');
 assert (select valid_until_at=now() from pitacco_private.commercial_contracts where id=c),'exact cutover';
 assert (select paid_until>now() from pitacco_private.fixo_prepaid_state where contract_id=nc),'coverage activated';
 cutoff:=(wed-2+time '12:00') at time zone 'America/Sao_Paulo';
 update pitacco_private.commercial_contracts set valid_until_at=cutoff where id=c;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values
 (s,'Delivery próprio',100,'accepted','proprio','completed',cutoff-interval '1 second','{"subtotal":100,"discount":10}'),
 (s,'Delivery próprio',100,'accepted','proprio','completed',cutoff,'{"subtotal":100,"discount":0}'),
 (s,'Delivery próprio',100,'accepted','proprio','completed',cutoff+interval '1 second','{"subtotal":100,"discount":0}'),
 (s,'iFood',100,'accepted','ifood','completed',cutoff-interval '1 second','{"subtotal":100,"discount":0}');
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values
 (s,'Delivery próprio',100,'pending','proprio','completed',cutoff-interval '2 seconds','{"subtotal":100,"discount":0}') returning id into pending_id;
 perform pitacco_private.run_commercial_billing();
 assert (select state='review_required' from pitacco_private.commercial_closings where contract_id=c and period_end=wed),'pending requires review';
 assert not exists(select 1 from pitacco_private.commercial_invoices where contract_id=c),'no premature invoice';
 update public.orders set status='cancelled' where id=pending_id;
 perform pitacco_private.run_commercial_billing();
 assert (select amount_cents=450 from pitacco_private.commercial_invoices where contract_id=c and kind='commission' and period_end=wed),'only pre-payment eligible orders';
 perform pitacco_private.run_commercial_billing();
 assert (select count(*)=1 from pitacco_private.commercial_invoices where contract_id=c),'no duplicate historical commission';
end $test$;
rollback;


begin;
do $test$
declare s uuid; c uuid; u uuid:=gen_random_uuid(); offer jsonb; wed date; cutoff timestamptz; preview jsonb;
begin
 assert pitacco_private.commission_product_base_by_source('ifood','{"subtotal":100,"discount":20,"delivery_fee_original":10,"delivery_fee_discount":10}')=9000;
 assert pitacco_private.commission_product_base_by_source('proprio','{"subtotal":100,"discount":20,"delivery_fee_discount":10}')=8000;
 assert pitacco_private.commission_product_base_by_source('ifood','{"subtotal":100,"discount":5,"delivery_fee_original":10,"delivery_fee_discount":10}') is null;
 assert pitacco_private.commission_product_base_by_source('ifood','{"subtotal":100,"discount":20,"delivery_fee_original":10,"delivery_fee_discount":10,"refund":true}') is null;
 assert pitacco_private.commission_product_base_by_source('ifood','{"subtotal":100,"discount":20}') is null;
 assert pitacco_private.commission_product_base_by_source('ifood','{"subtotal":100,"discount":0}')=10000;
 wed:=(now() at time zone 'America/Sao_Paulo')::date-((extract(isodow from now() at time zone 'America/Sao_Paulo')::int-3+7)%7);
 cutoff:=(wed-6+time '12:00') at time zone 'America/Sao_Paulo';
 insert into public.stores(name) values('Flex commission correction fixture') returning id into s;
 select x into offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,valid_from_at,terms,assigned_by)
 values(s,'2026-11-24-v4','free',wed-6,cutoff,offer,u) returning id into c;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values
 (s,'iFood',100,'accepted','ifood','completed',cutoff-interval '1 second','{"subtotal":100,"discount":0}'),
 (s,'iFood',90,'accepted','ifood','completed',cutoff,'{"subtotal":100,"discount":20,"delivery_fee_original":10,"delivery_fee_discount":10}'),
 (s,'Delivery próprio',50,'accepted','proprio','completed',cutoff+interval '1 second','{"subtotal":50,"discount":0}'),
 (s,'iFood',100,'cancelled','ifood','completed',cutoff+interval '2 seconds','{"subtotal":100,"discount":0}'),
 (s,'iFood',100,'accepted','ifood','completed',cutoff+interval '3 seconds','{"subtotal":100,"discount":0,"is_test":true}'),
 (s,'99Food',192.99,'accepted','99food','completed',cutoff+interval '4 seconds','{"subtotal":185,"discount":0,"total":192.99,"delivery_fee_customer":1,"provider_service_fee":6.99,"is_test":true,"test":true,"environment":"sandbox"}');
 assert pitacco_private.commission_product_base_by_source('99food','{"subtotal":185,"discount":0,"total":192.99,"delivery_fee_customer":1,"provider_service_fee":6.99}')=18500,'99Food product subtotal excludes delivery and provider service fee';
 preview:=pitacco_private.commercial_amount_calculate(s,wed-1);
 assert (preview->>'base_cents')::bigint=14000 and (preview->>'commission_cents')::bigint=280,'exact start and corrected product base';
 perform pitacco_private.refresh_flex_commission_closings();
 assert (select amount_cents=280 and state='calculated' from pitacco_private.commercial_closings where contract_id=c and period_end=wed),'same base in closing';
 -- Simulate an invoice existing before migration, which must keep its historical basis.
 insert into pitacco_private.flex_commission_legacy_periods values(c,wed);
 preview:=pitacco_private.commercial_amount_calculate(s,wed-1);
 assert (preview->>'base_cents')::bigint=13000 and (preview->>'commission_cents')::bigint=260,'legacy invoice formula retained';
 perform pitacco_private.refresh_flex_commission_closings();
 assert (select amount_cents=260 from pitacco_private.commercial_closings where contract_id=c and period_end=wed);
 assert not has_function_privilege('authenticated','pitacco_private.commission_product_base_by_source(text,jsonb)','execute');
end $test$;
rollback;

-- Exact weekly boundary, São Paulo local time: [Wednesday 00:00, Wednesday 00:00).
begin;
do $week_boundary$
declare s uuid; c uuid; u uuid:=gen_random_uuid(); offer jsonb; wed date; boundary timestamptz; previous jsonb; current_week jsonb; new_order uuid; first_order uuid;
begin
 wed:=(now() at time zone 'America/Sao_Paulo')::date-((extract(isodow from now() at time zone 'America/Sao_Paulo')::int-3+7)%7);
 boundary:=wed::timestamp at time zone 'America/Sao_Paulo';
 insert into public.stores(name) values('Flex weekly boundary fixture') returning id into s;
 select x into offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,valid_from_at,terms,assigned_by)
 values(s,'2026-11-24-v4','free',wed-7,(wed-7)::timestamp at time zone 'America/Sao_Paulo',offer,u) returning id into c;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt)
 values(s,'Delivery próprio',100,'accepted','proprio','completed',boundary-interval '1 microsecond','{"subtotal":100,"discount":10,"delivery_fee":15,"tip":5}')
 returning id into first_order;
 previous:=pitacco_private.commercial_amount_calculate(s,wed-1);
 current_week:=pitacco_private.commercial_amount_calculate(s,wed);
 assert (previous->>'period_start')::date=wed-7 and (previous->>'period_end_exclusive')::date=wed;
 assert (previous->>'due_at')::timestamptz=(wed+time '23:59') at time zone 'America/Sao_Paulo';
 assert (previous->>'grace_until')::timestamptz=(wed+2+time '23:59') at time zone 'America/Sao_Paulo';
 assert (previous->>'base_cents')::bigint=9000 and (previous->>'commission_cents')::bigint=180;
 assert (current_week->>'period_start')::date=wed and (current_week->>'period_end_exclusive')::date=wed+7;
 assert (current_week->>'commission_cents')::bigint=0,'new week begins at zero independently of old payment';
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt)
 values(s,'Delivery próprio',50,'accepted','proprio','ready',boundary,'{"subtotal":50,"discount":0}') returning id into new_order;
 current_week:=pitacco_private.commercial_amount_calculate(s,wed);
 assert (current_week->>'commission_cents')::bigint=0 and (current_week->>'unfinished_orders')::bigint=1;
 update public.orders set preparation_status='completed' where id=new_order;
 current_week:=pitacco_private.commercial_amount_calculate(s,wed);
 assert (current_week->>'commission_cents')::bigint=100 and (current_week->>'eligible_orders')::bigint=1,'new eligible sale updates accrued commission';
 previous:=pitacco_private.commercial_amount_calculate(s,wed-1);
 assert (previous->>'commission_cents')::bigint=180 and (previous->>'eligible_orders')::bigint=1,'no double count across midnight';
 perform pitacco_private.run_commercial_billing();
 assert (select amount_cents=180 from pitacco_private.commercial_invoices where contract_id=c and kind='commission' and period_end=wed);
 assert not exists(select 1 from pitacco_private.commercial_invoices where contract_id=c and kind='commission' and period_end>wed),'no premature invoice for current week';
end $week_boundary$;
rollback;

-- Same accrual for a merchant and platform owner; never a cross-store read,
-- and never a new restriction from an open weekly preview.
begin;
insert into auth.users(id,email) values
 ('ad100000-0000-0000-0000-000000000001','flex-live-owner@example.invalid'),
 ('ad100000-0000-0000-0000-000000000002','flex-live-manager@example.invalid');
insert into pitacco_private.platform_owner(user_id,login_name_hash) values ('ad100000-0000-0000-0000-000000000001',sha256(convert_to('00000000001','UTF8')));
insert into public.stores(id,name) values ('ad200000-0000-0000-0000-000000000001','Flex Live A'),('ad200000-0000-0000-0000-000000000002','Flex Live B');
insert into public.store_members(store_id,user_id,role) values ('ad200000-0000-0000-0000-000000000001','ad100000-0000-0000-0000-000000000002','gestor');
do $setup$
declare wed date; offer jsonb; s uuid; c uuid; i uuid; u uuid:='ad100000-0000-0000-0000-000000000001';
begin
 wed:=(now() at time zone 'America/Sao_Paulo')::date-((extract(isodow from now() at time zone 'America/Sao_Paulo')::int-3+7)%7);
 select x into offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 foreach s in array array['ad200000-0000-0000-0000-000000000001'::uuid,'ad200000-0000-0000-0000-000000000002'::uuid] loop
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,valid_from_at,terms,assigned_by)
 values(s,'2026-11-24-v4','free',wed-14,(wed-14)::timestamp at time zone 'America/Sao_Paulo',offer,u);
 end loop;
 update pitacco_private.commercial_billing_control set enforce_own_orders=true,payment_instructions='Teste isolado de cobrança',pix_cnpj='00000000000000',pix_recipient='Fixture de teste' where singleton;
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values
 ('ad200000-0000-0000-0000-000000000001','iFood',90,'accepted','ifood','completed',now(),'{"subtotal":100,"discount":20,"delivery_fee_original":10,"delivery_fee_discount":10}'),
 ('ad200000-0000-0000-0000-000000000002','Delivery próprio',50,'accepted','proprio','completed',now(),'{"subtotal":50,"discount":0}'),
 ('ad200000-0000-0000-0000-000000000001','Delivery próprio',999,'cancelled','proprio','completed',now(),'{"subtotal":999,"discount":0}');
 assert not pitacco_private.commercial_orders_blocked('ad200000-0000-0000-0000-000000000001');
end $setup$;
set local role authenticated;
select set_config('request.jwt.claim.sub','ad100000-0000-0000-0000-000000000002',true);
do $merchant$
declare a uuid:='ad200000-0000-0000-0000-000000000001'; p jsonb;
begin
 p:=public.pitacco_flex_store_live(a);
 assert p->'preview'=public.pitacco_commercial_amount_preview(a,null);
 assert p->'preview'->>'commission_cents'='180';
 assert p->'gate'->>'orders_blocked'='false';
 begin perform public.pitacco_flex_store_live('ad200000-0000-0000-0000-000000000002');
 raise exception 'cross-store access' using errcode='P0002';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_owner_flex_live(null,0);
 raise exception 'owner access' using errcode='P0002';exception when insufficient_privilege then null;end;
end $merchant$;
select set_config('request.jwt.claim.sub','ad100000-0000-0000-0000-000000000001',true);
do $owner$
declare a uuid:='ad200000-0000-0000-0000-000000000001'; p jsonb;
begin
 p:=public.pitacco_owner_flex_live(a,0);
 assert p->>'total_cents'='180' and p->>'store_count'='1';
 assert p->'rows'->0->'preview'=public.pitacco_commercial_amount_preview(a,null);
 p:=public.pitacco_owner_flex_live(null,0);
 assert (p->>'known_total_cents')::numeric>=280;
 assert not has_function_privilege('anon','public.pitacco_flex_store_live(uuid)','execute');
end $owner$;
reset role;
do $debt$
declare a uuid:='ad200000-0000-0000-0000-000000000001'; b uuid:='ad200000-0000-0000-0000-000000000002'; u uuid:='ad100000-0000-0000-0000-000000000001'; c uuid; i uuid; wed date;
begin
 wed:=(now() at time zone 'America/Sao_Paulo')::date-((extract(isodow from now() at time zone 'America/Sao_Paulo')::int-3+7)%7);
 select id into c from pitacco_private.commercial_contracts where store_id=a;
 -- A calculated closing alone, even if its nominal due date is past, is not a debt.
 insert into pitacco_private.commercial_closings(contract_id,store_id,kind,period_start,period_end,due_at,grace_until,amount_cents,state,details)
 values(c,a,'commission',wed-7,wed,now()-interval '1 hour',now()+interval '47 hours',200,'calculated','{}');
 assert not pitacco_private.commercial_orders_blocked(a);
 insert into pitacco_private.commercial_invoices(contract_id,kind,period_end,amount_cents,due_at,grace_until)
 values(c,'commission',wed,200,now()-interval '1 hour',now()+interval '47 hours') returning id into i;
 assert not pitacco_private.commercial_orders_blocked(a),'no block during 48h tolerance';
 assert pitacco_private.control_store_order_gate(a)->>'orders_blocked'='false';
 update pitacco_private.commercial_invoices set due_at=now()-interval '49 hours',grace_until=now()-interval '1 hour' where id=i;
 assert pitacco_private.commercial_orders_blocked(a),'confirmed overdue invoice blocks';
 assert pitacco_private.control_store_order_gate(a)->>'orders_blocked'='true';
 assert not pitacco_private.commercial_orders_blocked(b),'debt does not cross stores';
 update pitacco_private.commercial_closings set amount_cents=199 where contract_id=c and period_end=wed and kind='commission';
 assert not pitacco_private.commercial_orders_blocked(a),'inconsistent calculation requires review, not overdue block';
 update pitacco_private.commercial_closings set amount_cents=200,state='review_required' where contract_id=c and period_end=wed and kind='commission';
 assert not pitacco_private.commercial_orders_blocked(a),'unresolved closing does not block';
 update pitacco_private.commercial_closings set state='calculated' where contract_id=c and period_end=wed and kind='commission';
 assert pitacco_private.commercial_orders_blocked(a);
 insert into pitacco_private.commercial_manual_payments(invoice_id,amount_cents,reference,verified_by,note) values(i,200,'FLEX-LIVE-TEST-'||gen_random_uuid()::text,u,'Fixture payment');
 assert not pitacco_private.commercial_orders_blocked(a),'confirmed payment clears restriction';
 assert pitacco_private.control_store_order_gate(a)->>'orders_blocked'='false';
 assert (pitacco_private.commercial_amount_calculate(a,null)->>'commission_cents')::bigint=180,'new week accrual not changed by paying last week';
end $debt$;
set local role authenticated;
select set_config('request.jwt.claim.sub','ad100000-0000-0000-0000-000000000002',true);
do $paid$
declare a uuid:='ad200000-0000-0000-0000-000000000001'; p jsonb;
begin
 p:=public.pitacco_flex_store_live(a);
 assert p->'gate'->>'orders_blocked'='false';
 assert p->'notice'->>'orders_blocked'='false';
 assert public.pitacco_store_subscription_status(a)->>'orders_blocked'='false';
 assert p->'preview'->>'commission_cents'='180';
end $paid$;
reset role;
rollback;
