-- Disposable DB; no live data. Verify installation and private ledger permissions.
begin;
do $test$ declare f text;
begin
 assert to_regprocedure('public.pitacco_own_return_account_balances(uuid)') is not null;
 assert not has_function_privilege('anon','public.pitacco_own_return_account_balances(uuid)','execute');
 assert not has_function_privilege('authenticated','pitacco_private.own_return_account_balance(uuid,uuid)','execute');
 assert pitacco_private.own_return_account_balance('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002')=0;
 select pg_get_functiondef('public.pitacco_own_return_post_damage(uuid)'::regprocedure) into f;
 assert position('insufficient_unpaid_balance' in f)=0 and position('period_already_paid' in f)=0;
 assert position('pg_advisory_xact_lock' in f)>0;
 assert position('own_return_damage_withdrawals' in f)>0;
 select pg_get_functiondef('pitacco_private.own_return_guard_payout()'::regprocedure) into f;
 assert position('own_return_account_balance' in f)>0 and position('least(available' in f)>0;
end $test$;
-- Synthetic fixture only. The earlier payout is fully settled; a debit
-- must still post immediately. Backdate the debit in this disposable fixture
-- to represent a closed calendar month, then add later legitimate earnings.
insert into auth.users(id,email) values
 ('10000000-0000-4000-8000-000000009111','negative-balance-manager@example.invalid'),
 ('10000000-0000-4000-8000-000000009112','negative-balance-courier@example.invalid'),
 ('10000000-0000-4000-8000-000000009113','negative-balance-outsider@example.invalid');
insert into public.stores(id,name,dispatch_mode,max_orders_per_trip) values
 ('20000000-0000-4000-8000-000000009111','Negative Balance Fixture','manual',4);
insert into public.store_members(store_id,user_id,role) values
 ('20000000-0000-4000-8000-000000009111','10000000-0000-4000-8000-000000009111','gestor');
insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 select '20000000-0000-4000-8000-000000009111',v.revision,'free',(now() at time zone 'America/Sao_Paulo')::date-1,x,'10000000-0000-4000-8000-000000009111'
 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x
 where v.revision='2026-11-24-v4' and x->>'code'='free';
insert into public.couriers(id,user_id,name,fleet_type,store_id,active,available) values
 ('30000000-0000-4000-8000-000000009111','10000000-0000-4000-8000-000000009112','Negative Balance Fixture','propria','20000000-0000-4000-8000-000000009111',true,true);
insert into public.orders(id,store_id,channel,gross,status,preparation_status,source,receipt) values
 ('40000000-0000-4000-8000-000000009111','20000000-0000-4000-8000-000000009111','Delivery próprio',35,'accepted','ready','proprio','{"logistics":"loja","items":[{"name":"Fixture","quantity":1}]}');
insert into public.deliveries(id,store_id,order_id,courier_id,customer_name,address,source,logistics_provider,status,collected_at)
 values('50000000-0000-4000-8000-000000009111','20000000-0000-4000-8000-000000009111','40000000-0000-4000-8000-000000009111','30000000-0000-4000-8000-000000009111','Fixture','Teste','proprio','loja','retirada',now());
-- Seed the financial boundary after receipt; physical custody is tested in
-- the separate return workflow suite. No production orders are involved.
insert into pitacco_private.own_delivery_returns(delivery_id,store_id,order_id,courier_id,reason,state,items,inspection,damage_review_pending,received_at)
 values('50000000-0000-4000-8000-000000009111','20000000-0000-4000-8000-000000009111','40000000-0000-4000-8000-000000009111','30000000-0000-4000-8000-000000009111','damaged','received','[{"line":1,"name":"Fixture","quantity":1}]','[{"line":1,"eligible":0,"quarantine":0,"damaged":1,"missing":0,"safety_checked":false}]',true,now());
insert into pitacco_private.own_return_damage_decisions(delivery_id,decision,loss_cents,debit_cents,actor,justification,evidence_hash,legal_basis)
 values('50000000-0000-4000-8000-000000009111','approved_pending_posting',3500,3500,'10000000-0000-4000-8000-000000009111','Apuração sintética de teste',repeat('a',64),'agreement_and_proven_fault');
insert into public.pitacco_courier_daily_allowances(store_id,courier_id,work_date,amount) values
 ('20000000-0000-4000-8000-000000009111','30000000-0000-4000-8000-000000009111',(now() at time zone 'America/Sao_Paulo')::date-40,20);
insert into public.pitacco_courier_payouts(store_id,courier_id,period_start,period_end,amount) values
 ('20000000-0000-4000-8000-000000009111','30000000-0000-4000-8000-000000009111',(now() at time zone 'America/Sao_Paulo')::date-40,(now() at time zone 'America/Sao_Paulo')::date-40,20);
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000009113',true);
do $test$ begin
 begin perform public.pitacco_own_return_post_damage('50000000-0000-4000-8000-000000009111');raise exception 'TEST FAILURE outsider';exception when insufficient_privilege then null;end;
 begin perform public.pitacco_own_return_account_balances('20000000-0000-4000-8000-000000009111');raise exception 'TEST FAILURE outsider balance';exception when insufficient_privilege then null;end;
end $test$;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000009111',true);
do $test$ declare j jsonb;begin
 j:=public.pitacco_own_return_post_damage('50000000-0000-4000-8000-000000009111');
 assert j->>'posted'='true';
 j:=public.pitacco_own_return_post_damage('50000000-0000-4000-8000-000000009111');
 assert j->>'posted'='true';
 j:=public.pitacco_own_return_account_balances('20000000-0000-4000-8000-000000009111');
 assert (j->0->>'balance')::numeric=-35;
end $test$;
reset role;
do $test$ begin
 assert (select count(*)=1 from pitacco_private.own_return_balance_entries where delivery_id='50000000-0000-4000-8000-000000009111' and kind='debit');
end $test$;
update pitacco_private.own_return_balance_entries set effective_date=(now() at time zone 'America/Sao_Paulo')::date-40
 where delivery_id='50000000-0000-4000-8000-000000009111' and kind='debit';
insert into public.pitacco_courier_daily_allowances(store_id,courier_id,work_date,amount) values
 ('20000000-0000-4000-8000-000000009111','30000000-0000-4000-8000-000000009111',(now() at time zone 'America/Sao_Paulo')::date,20);
do $test$ declare d date:=(now() at time zone 'America/Sao_Paulo')::date;begin
 assert pitacco_private.own_return_account_balance('20000000-0000-4000-8000-000000009111','30000000-0000-4000-8000-000000009111')=-15;
 begin
  insert into public.pitacco_courier_payouts(store_id,courier_id,period_start,period_end,amount) values
 ('20000000-0000-4000-8000-000000009111','30000000-0000-4000-8000-000000009111',d,d,1);
  raise exception 'TEST FAILURE negative payout';
 exception when object_not_in_prerequisite_state then null;end;
end $test$;
set local role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000009111',true);
do $test$ declare j jsonb;begin
 j:=public.pitacco_own_return_reverse_damage('50000000-0000-4000-8000-000000009111','Reversão sintética de teste');
 assert j->>'reversed'='true';
 j:=public.pitacco_own_return_reverse_damage('50000000-0000-4000-8000-000000009111','Reversão sintética de teste');
 assert j->>'reversed'='true';
 j:=public.pitacco_own_return_account_balances('20000000-0000-4000-8000-000000009111');
 assert (j->0->>'balance')::numeric=20;
end $test$;
reset role;
do $test$ begin
 assert (select count(*)=1 from public.pitacco_courier_payouts where store_id='20000000-0000-4000-8000-000000009111');
 assert (select count(*)=2 from pitacco_private.own_return_balance_entries where delivery_id='50000000-0000-4000-8000-000000009111');
end $test$;
rollback;
