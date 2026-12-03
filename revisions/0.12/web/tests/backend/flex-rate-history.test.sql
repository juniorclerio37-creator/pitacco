begin;
do $test$
declare s uuid; t uuid; u uuid:=gen_random_uuid(); c uuid; d uuid; wed date; offer jsonb; p jsonb; inv uuid;
begin
 wed:=(now() at time zone 'America/Sao_Paulo')::date-((extract(isodow from now() at time zone 'America/Sao_Paulo')::int-3+7)%7);
 insert into auth.users(id,email) values(u,'flex-rate-fixture@example.invalid');
 insert into public.stores(name) values('Flex default fixture') returning id into s;
 insert into public.stores(name) values('Flex override fixture') returning id into t;
 select x into offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision='2026-11-24-v4' and x->>'code'='free';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 values(s,'2026-11-24-v4','free',wed-21,offer,u) returning id into c;
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)
 values(t,'2026-11-24-v4','free',wed-21,offer,u) returning id into d;
 insert into pitacco_private.flex_rate_history(store_id,effective_from,rate_bps,actor_id,reason) values
 (null,wed-14,300,u,'Simulação histórica'),(t,wed-14,150,u,'Taxa individual'),
 (null,wed-7,400,u,'Nova taxa padrão'),(t,wed,null,u,'Retornar ao padrão'),
 (null,wed+7,500,u,'Taxa futura');
 assert pitacco_private.flex_cycle_rate(s,wed-14,200)=200,'Contract rate before first rate change';
 assert pitacco_private.flex_cycle_rate(s,wed-7,200)=300,'First default cycle';
 assert pitacco_private.flex_cycle_rate(t,wed-7,200)=150,'Store override';
 assert pitacco_private.flex_cycle_rate(t,wed,200)=150,'Override survives global rate change';
 assert pitacco_private.flex_cycle_rate(t,wed+7,200)=400,'Reset to global';
 assert pitacco_private.flex_cycle_rate(s,wed+14,200)=500,'Future cycle only';
 insert into public.orders(store_id,channel,gross,status,source,preparation_status,created_at,receipt) values
 (s,'Delivery próprio',100,'accepted','proprio','completed',(wed-20)::timestamp at time zone 'America/Sao_Paulo','{"subtotal":100,"discount":0}'),
 (s,'Delivery próprio',100,'accepted','proprio','completed',(wed-13)::timestamp at time zone 'America/Sao_Paulo','{"subtotal":100,"discount":0}'),
 (s,'Delivery próprio',100,'accepted','proprio','completed',(wed-6)::timestamp at time zone 'America/Sao_Paulo','{"subtotal":100,"discount":0}'),
 (t,'Delivery próprio',100,'accepted','proprio','completed',(wed-6)::timestamp at time zone 'America/Sao_Paulo','{"subtotal":100,"discount":0}');
 p:=pitacco_private.commercial_amount_calculate(s,wed-1);
 assert (p->>'commission_basis_points')::int=400 and (p->>'commission_cents')::bigint=400,'Preview uses cycle default';
 p:=pitacco_private.commercial_amount_calculate(t,wed-1);
 assert (p->>'commission_basis_points')::int=150 and (p->>'commission_cents')::bigint=150,'Preview uses store override';
 perform pitacco_private.run_commercial_billing();
 assert (select amount_cents=200 from pitacco_private.commercial_invoices where contract_id=c and kind='commission' and period_end=wed-14),'Earlier cycle unchanged';
 assert (select amount_cents=300 from pitacco_private.commercial_invoices where contract_id=c and kind='commission' and period_end=wed-7),'Historical global rate';
 select id into inv from pitacco_private.commercial_invoices where contract_id=d and kind='commission' and period_end=wed;
 assert inv is not null,'Individual invoice exists';
 assert (select amount_cents=150 from pitacco_private.commercial_invoices where id=inv),'Invoice matches preview';
 assert (select rate_bps=150 from pitacco_private.flex_invoice_review_baselines where invoice_id=inv),'Refund adjustments retain invoice rate';
 perform pitacco_private.refresh_flex_commission_closings();
 assert (select amount_cents=150 and (details->>'commission_basis_points')::int=150 from pitacco_private.commercial_closings where contract_id=d and kind='commission' and period_end=wed),'Refresh preserves original cycle rate';
 assert not has_table_privilege('authenticated','pitacco_private.flex_rate_history','select');
 assert not has_function_privilege('authenticated','pitacco_private.schedule_flex_rate(uuid,integer,text)','execute');
end $test$;
rollback;
