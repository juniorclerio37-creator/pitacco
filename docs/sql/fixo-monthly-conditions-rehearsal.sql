-- #338: private policy and immutable cycle quote foundation.
-- Not a production migration. The billing engine and provider reconciliation
-- must consume the quote atomically before administrative writes are exposed.
begin;
create table pitacco_private.fixo_monthly_conditions(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null references public.stores(id),
 actor_id uuid not null,
 recorded_at timestamptz not null default clock_timestamp(),
 mode text not null check(mode in ('standard','percent','amount','exempt')),
 discount_units integer not null,
 validity text not null check(validity in ('next','until','indefinite')),
 valid_through date,
 reason text not null check(length(btrim(reason)) between 5 and 500),
 check((mode in ('standard','exempt') and discount_units=0) or
       (mode='percent' and discount_units between 1 and 10000) or
       (mode='amount' and discount_units>0)),
 check((validity='until')=(valid_through is not null)),
 check(mode<>'standard' or validity='indefinite')
);
create index fixo_monthly_conditions_store_latest on pitacco_private.fixo_monthly_conditions(store_id,recorded_at desc,id desc);
alter table pitacco_private.fixo_monthly_conditions enable row level security;
revoke all on pitacco_private.fixo_monthly_conditions from public,anon,authenticated,service_role;

create table pitacco_private.fixo_monthly_condition_cycles(
 contract_id uuid not null references pitacco_private.commercial_contracts(id),
 cycle_due_at timestamptz not null,
 condition_id uuid references pitacco_private.fixo_monthly_conditions(id),
 base_cents bigint not null check(base_cents>0),
 due_cents bigint not null check(due_cents>=0 and due_cents<=base_cents),
 created_at timestamptz not null default clock_timestamp(),
 primary key(contract_id,cycle_due_at)
);
create index fixo_monthly_condition_cycles_condition on pitacco_private.fixo_monthly_condition_cycles(condition_id);
alter table pitacco_private.fixo_monthly_condition_cycles enable row level security;
revoke all on pitacco_private.fixo_monthly_condition_cycles from public,anon,authenticated,service_role;

-- Percent represented in basis points; nominal discount in integer cents.
create function pitacco_private.fixo_monthly_net(p_base bigint,p_mode text,p_units integer)
returns bigint language plpgsql immutable strict set search_path='' as $f$
begin
 if p_base<=0 or p_units<0 then raise exception 'Valor inválido';end if;
 case p_mode
 when 'standard' then if p_units=0 then return p_base;end if;
 when 'exempt' then if p_units=0 then return 0;end if;
 when 'percent' then if p_units between 1 and 10000 then return p_base-round(p_base::numeric*p_units/10000)::bigint;end if;
 when 'amount' then if p_units between 1 and p_base then return p_base-p_units;end if;
 else null;
 end case;
 raise exception 'Desconto inválido' using errcode='22023';
end $f$;
revoke all on function pitacco_private.fixo_monthly_net(bigint,text,integer) from public,anon,authenticated,service_role;

-- Existing quotes are never recalculated. One-time conditions are consumed
-- once per store, and superseded conditions never silently reactivate.
-- Call from the billing transaction while holding the store/contract lock.
create function pitacco_private.fixo_monthly_cycle_quote(p_contract uuid,p_due timestamptz)
returns pitacco_private.fixo_monthly_condition_cycles
language plpgsql set search_path='' as $f$
declare c pitacco_private.commercial_contracts%rowtype;
 rule pitacco_private.fixo_monthly_conditions%rowtype;
 quote pitacco_private.fixo_monthly_condition_cycles%rowtype;
 base bigint; net bigint; rule_id uuid;
begin
 if p_due is null then raise exception 'Vencimento obrigatório';end if;
 select * into c from pitacco_private.commercial_contracts where id=p_contract and plan_code='complete' for update;
 if not found then raise exception 'Contrato Fixo indisponível';end if;
 select * into quote from pitacco_private.fixo_monthly_condition_cycles where contract_id=p_contract and cycle_due_at=p_due;
 if found then return quote;end if;
 if c.valid_until_at is not null then raise exception 'Contrato encerrado';end if;
 base:=(c.terms->>'monthly_cents')::bigint;
 if base is null or base<=0 then raise exception 'Mensalidade contratual inválida';end if;
 net:=base;
 select * into rule from pitacco_private.fixo_monthly_conditions where store_id=c.store_id order by recorded_at desc,id desc limit 1;
 if found and rule.mode<>'standard'
 and (rule.validity<>'until' or (p_due at time zone 'America/Sao_Paulo')::date<=rule.valid_through)
 and (rule.validity<>'next' or not exists(select 1 from pitacco_private.fixo_monthly_condition_cycles q where q.condition_id=rule.id))
 then
  net:=pitacco_private.fixo_monthly_net(base,rule.mode,rule.discount_units);
  rule_id:=rule.id;
 end if;
 insert into pitacco_private.fixo_monthly_condition_cycles(contract_id,cycle_due_at,condition_id,base_cents,due_cents)
 values(p_contract,p_due,rule_id,base,net) returning * into quote;
 return quote;
end $f$;
revoke all on function pitacco_private.fixo_monthly_cycle_quote(uuid,timestamptz) from public,anon,authenticated,service_role;
do $test$
begin
 assert pitacco_private.fixo_monthly_net(5990,'standard',0)=5990;
 assert pitacco_private.fixo_monthly_net(5990,'percent',5000)=2995;
 assert pitacco_private.fixo_monthly_net(5990,'amount',1000)=4990;
 assert pitacco_private.fixo_monthly_net(5990,'exempt',0)=0;
 assert pitacco_private.fixo_monthly_net(5990,'percent',10000)=0;
 begin perform pitacco_private.fixo_monthly_net(5990,'amount',5991);raise exception 'TEST excessive discount';exception when invalid_parameter_value then null;end;
 begin perform pitacco_private.fixo_monthly_net(5990,'percent',10001);raise exception 'TEST excessive rate';exception when invalid_parameter_value then null;end;
 assert not has_function_privilege('authenticated','pitacco_private.fixo_monthly_cycle_quote(uuid,timestamptz)','execute');
end $test$;
do $test$
declare u uuid:=gen_random_uuid(); s uuid; other_s uuid; c uuid; other_c uuid; rev text; offer jsonb; q pitacco_private.fixo_monthly_condition_cycles%rowtype; due timestamptz:=now()+interval '1 day';
begin
 insert into auth.users(id,email) values(u,u::text||'@example.invalid');
 insert into public.stores(name) values('Fixture desconto') returning id into s;
 insert into public.stores(name) values('Fixture isolada') returning id into other_s;
 select revision into rev from public.pitacco_plan_catalog_signal where singleton;
 select x into offer from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision=rev and x->>'code'='complete';
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by) values(s,rev,'complete',current_date,offer,u) returning id into c;
 insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by) values(other_s,rev,'complete',current_date,offer,u) returning id into other_c;
 insert into pitacco_private.fixo_monthly_conditions(store_id,actor_id,mode,discount_units,validity,reason) values(s,u,'percent',5000,'next','Desconto único sintético');
 q:=pitacco_private.fixo_monthly_cycle_quote(c,due);assert q.due_cents=2995;
 q:=pitacco_private.fixo_monthly_cycle_quote(other_c,due);assert q.due_cents=5990;
 q:=pitacco_private.fixo_monthly_cycle_quote(c,due+interval '1 month');assert q.due_cents=5990;
 insert into pitacco_private.fixo_monthly_conditions(store_id,actor_id,mode,discount_units,validity,reason) values(s,u,'exempt',0,'indefinite','Isenção sintética');
 q:=pitacco_private.fixo_monthly_cycle_quote(c,due);assert q.due_cents=2995;
 q:=pitacco_private.fixo_monthly_cycle_quote(c,due+interval '2 months');assert q.due_cents=0;
 insert into pitacco_private.fixo_monthly_conditions(store_id,actor_id,mode,discount_units,validity,reason) values(s,u,'standard',0,'indefinite','Revogação sintética');
 q:=pitacco_private.fixo_monthly_cycle_quote(c,due+interval '3 months');assert q.due_cents=5990;
 assert not exists(select 1 from pitacco_private.commercial_invoices where contract_id in(c,other_c));
 raise notice 'FIXO_MONTHLY_CONDITIONS_QUOTE_OK';
end $test$;

-- Exempt coverage has its own ledger, never a payment or payable invoice.
create table pitacco_private.fixo_monthly_waived_coverage(
 contract_id uuid not null,
 cycle_due_at timestamptz not null,
 condition_id uuid not null references pitacco_private.fixo_monthly_conditions(id),
 coverage_start timestamptz not null,
 coverage_end timestamptz not null check(coverage_end>coverage_start),
 actor_id uuid not null,
 created_at timestamptz not null default clock_timestamp(),
 primary key(contract_id,cycle_due_at),
 foreign key(contract_id,cycle_due_at) references pitacco_private.fixo_monthly_condition_cycles(contract_id,cycle_due_at)
);
alter table pitacco_private.fixo_monthly_waived_coverage enable row level security;
revoke all on pitacco_private.fixo_monthly_waived_coverage from public,anon,authenticated,service_role;

-- Invoked only from the existing invoice worker after its unpaid-invoice check
-- and with prepaid-state/contract locks held. Do not issue a zero-value invoice.
create function pitacco_private.apply_fixo_waived_cycle(p_contract uuid,p_due timestamptz)
returns void language plpgsql set search_path='' as $f$
declare st pitacco_private.fixo_prepaid_state%rowtype; c pitacco_private.commercial_contracts%rowtype;
 q pitacco_private.fixo_monthly_condition_cycles%rowtype; actor uuid; cutoff timestamptz; next_end timestamptz;
begin
 if p_due>now() then return;end if;
 select * into strict st from pitacco_private.fixo_prepaid_state where contract_id=p_contract for update;
 select * into strict c from pitacco_private.commercial_contracts where id=p_contract for update;
 select * into strict q from pitacco_private.fixo_monthly_condition_cycles where contract_id=p_contract and cycle_due_at=p_due;
 if q.due_cents<>0 or q.condition_id is null or c.plan_code<>'complete' or c.valid_until_at is not null then raise exception 'Isenção indisponível';end if;
 if exists(select 1 from pitacco_private.fixo_monthly_waived_coverage where contract_id=p_contract and cycle_due_at=p_due) then return;end if;
 if exists(select 1 from pitacco_private.commercial_invoices i left join pitacco_private.commercial_manual_payments m on m.invoice_id=i.id where i.contract_id=p_contract and m.invoice_id is null) then raise exception 'Fatura existente exige conciliação';end if;
 -- During initial scheduling the request is still pending. Defer until the
 -- scheduler has recorded the payable state; never overwrite its final update.
 if st.activated_at is null and st.request_id is not null and not exists(select 1 from pitacco_private.plan_change_requests where id=st.request_id and store_id=c.store_id and status='in_review') then return;end if;
 if st.paid_until is not null and st.paid_until is distinct from p_due then raise exception 'Ciclo alterado';end if;
 select actor_id into strict actor from pitacco_private.fixo_monthly_conditions where id=q.condition_id and store_id=c.store_id;
 cutoff:=greatest(now(),p_due);
 next_end:=pitacco_private.fixo_prepaid_next_end(cutoff,null);
 if st.activated_at is null then
  if st.previous_flex_contract is not null then
   update pitacco_private.commercial_contracts set valid_until_at=cutoff where id=st.previous_flex_contract and store_id=c.store_id and plan_code='free' and valid_until_at is null;
   if not found then raise exception 'Contrato Flex anterior indisponível';end if;
  end if;
  update pitacco_private.commercial_contracts set effective_from=(cutoff at time zone 'America/Sao_Paulo')::date,valid_from_at=cutoff where id=c.id;
  update pitacco_private.plan_change_requests set status='approved',updated_at=now(),decided_by=actor,decision_note='Ativação por isenção comercial registrada.' where id=st.request_id and status='in_review';
 end if;
 insert into pitacco_private.fixo_monthly_waived_coverage(contract_id,cycle_due_at,condition_id,coverage_start,coverage_end,actor_id)
 values(c.id,p_due,q.condition_id,cutoff,next_end,actor);
 update pitacco_private.fixo_prepaid_state set activated_at=coalesce(activated_at,cutoff),paid_until=next_end where contract_id=c.id;
 insert into public.subscriptions(store_id,status,monthly_amount,due_date,updated_at)
 values(c.store_id,'ativa',0,(next_end at time zone 'America/Sao_Paulo')::date,now())
 on conflict(store_id) do update set status=excluded.status,monthly_amount=excluded.monthly_amount,due_date=excluded.due_date,updated_at=excluded.updated_at;
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details)
 values(c.store_id,actor,'fixo_monthly_waiver_applied',jsonb_build_object('contract_id',c.id,'condition_id',q.condition_id,'cycle_due_at',p_due,'coverage_end',next_end));
end $f$;
revoke all on function pitacco_private.apply_fixo_waived_cycle(uuid,timestamptz) from public,anon,authenticated,service_role;

-- Rehearse both invoice pricing and explicit no-payment waiver coverage.
do $patch$
declare d text; a text;
begin
 select pg_get_functiondef('pitacco_private.ensure_fixo_prepaid_invoice(uuid)'::regprocedure) into d;
 a:='v_start date; v_end date;';
 if strpos(d,a)=0 then raise exception 'Unexpected invoice declarations';end if;
 d:=replace(d,a,a||' quote pitacco_private.fixo_monthly_condition_cycles%rowtype;');
 a:='v_start:=(v_due at time zone ''America/Sao_Paulo'')::date;';
 if strpos(d,a)=0 then raise exception 'Unexpected invoice cycle anchor';end if;
 d:=replace(d,a,'quote:=pitacco_private.fixo_monthly_cycle_quote(c.id,v_due); if quote.due_cents=0 then perform pitacco_private.apply_fixo_waived_cycle(c.id,v_due); return null;end if; '||a);
 if strpos(d,'end,5990,')=0 or strpos(d,'v_end,5990,v_due,')=0 then raise exception 'Unexpected invoice price anchor';end if;
 d:=replace(d,'end,5990,','end,quote.due_cents,');
 d:=replace(d,'v_end,5990,v_due,','v_end,quote.due_cents,v_due,');
 execute d;
 select pg_get_functiondef('pitacco_private.fixo_prepaid_manual_confirmed()'::regprocedure) into d;
 a:='if new.amount_cents<>5990 or i.amount_cents<>5990 then';
 if strpos(d,a)=0 then raise exception 'Unexpected settlement price anchor';end if;
 d:=replace(d,a,$guard$if new.amount_cents is distinct from i.amount_cents or i.amount_cents is distinct from coalesce(
 (select q.due_cents from pitacco_private.fixo_monthly_condition_cycles q where q.contract_id=i.contract_id and q.cycle_due_at=i.due_at),
 5990::bigint) or not exists(select 1 from pitacco_private.commercial_closings b where b.contract_id=i.contract_id and b.kind=i.kind and b.period_end=i.period_end and b.amount_cents=i.amount_cents and b.state='calculated') then$guard$);
 d:=replace(d,'values(c.store_id,''ativa'',59.90,','values(c.store_id,''ativa'',i.amount_cents::numeric/100,');
 execute d;
end $patch$;

do $test$
declare u uuid:=gen_random_uuid(); s uuid; c uuid; inv uuid; req uuid; rev text; amount bigint;
begin
 insert into auth.users(id,email) values(u,u::text||'@example.invalid');
 insert into public.stores(name) values('Fixture cobrança com desconto') returning id into s;
 insert into public.store_members(store_id,user_id,role) values(s,u,'gestor');
 perform set_config('request.jwt.claim.sub',u::text,true);
 rev:=public.pitacco_merchant_plan_options(s)->>'terms_version';
 insert into pitacco_private.fixo_monthly_conditions(store_id,actor_id,mode,discount_units,validity,reason) values(s,u,'percent',5000,'next','Desconto sintético antes de faturar');
 req:=public.pitacco_merchant_confirm_plan_change(s,'complete',rev);
 select contract_id into strict c from pitacco_private.fixo_prepaid_state where request_id=req;
 select id,amount_cents into strict inv,amount from pitacco_private.commercial_invoices where contract_id=c;
 assert amount=2995;
 insert into pitacco_private.fixo_monthly_conditions(store_id,actor_id,mode,discount_units,validity,reason) values(s,u,'standard',0,'indefinite','Retorno ao padrão sintético');
 assert pitacco_private.ensure_fixo_prepaid_invoice(c)=inv;
 assert (select amount_cents=2995 from pitacco_private.commercial_invoices where id=inv);
 begin
  insert into pitacco_private.commercial_manual_payments(invoice_id,amount_cents,reference,verified_by,note) values(inv,5990,'TEST-'||gen_random_uuid(),u,'Montante divergente sintético');
  raise exception 'TEST wrong amount accepted';
 exception when others then if sqlerrm like 'TEST %' then raise;end if;end;
 insert into pitacco_private.commercial_manual_payments(invoice_id,amount_cents,reference,verified_by,note) values(inv,2995,'TEST-'||gen_random_uuid(),u,'Confirmação sintética de desconto');
 assert (select activated_at is not null and paid_until>now() from pitacco_private.fixo_prepaid_state where contract_id=c);
 assert (select status='approved' from pitacco_private.plan_change_requests where id=req);
 raise notice 'FIXO_DISCOUNTED_INVOICE_SETTLEMENT_OK';
end $test$;

do $test$
declare u uuid:=gen_random_uuid(); s uuid; c uuid; req uuid; rev text; coverage timestamptz; due timestamptz;
begin
 insert into auth.users(id,email) values(u,u::text||'@example.invalid');
 insert into public.stores(name) values('Fixture mensalidade isenta') returning id into s;
 insert into public.store_members(store_id,user_id,role) values(s,u,'gestor');
 perform set_config('request.jwt.claim.sub',u::text,true);
 rev:=public.pitacco_merchant_plan_options(s)->>'terms_version';
 insert into pitacco_private.fixo_monthly_conditions(store_id,actor_id,mode,discount_units,validity,reason) values(s,u,'exempt',0,'indefinite','Isenção sintética');
 req:=public.pitacco_merchant_confirm_plan_change(s,'complete',rev);
 select contract_id,first_due_at into strict c,due from pitacco_private.fixo_prepaid_state where request_id=req;
 perform pitacco_private.ensure_fixo_prepaid_invoice(c);
 select paid_until into strict coverage from pitacco_private.fixo_prepaid_state where contract_id=c;
 assert coverage>now();
 assert (select status='approved' from pitacco_private.plan_change_requests where id=req);
 assert pitacco_private.commercial_plan_access(s)='ready';
 assert (select count(*)=1 from pitacco_private.fixo_monthly_waived_coverage where contract_id=c);
 assert not exists(select 1 from pitacco_private.commercial_invoices where contract_id=c);
 perform pitacco_private.apply_fixo_waived_cycle(c,due);
 assert (select paid_until=coverage from pitacco_private.fixo_prepaid_state where contract_id=c);
 assert (select count(*)=1 from pitacco_private.fixo_monthly_waived_coverage where contract_id=c);
 assert not exists(select 1 from pitacco_private.commercial_manual_payments m join pitacco_private.commercial_invoices i on i.id=m.invoice_id where i.contract_id=c);
 raise notice 'FIXO_WAIVER_WITHOUT_PAYMENT_OK';
end $test$;
rollback;
