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
rollback;
