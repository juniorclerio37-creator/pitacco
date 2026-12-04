-- Stage after own-delivery-return-workflow.sql; do not apply independently.
-- The existing settlement uses bounded periods. Debit only from unencumbered
-- same-day earnings; never create a negative balance or silently carry debt.
begin;
create table if not exists pitacco_private.own_return_balance_entries(
 delivery_id uuid not null references pitacco_private.own_return_damage_decisions(delivery_id) on delete restrict,
 store_id uuid not null references public.stores(id),
 courier_id uuid not null references public.couriers(id),
 kind text not null check(kind in ('debit','reversal')),
 effective_date date not null,
 cents bigint not null check(cents between 1 and 100000000),
 actor uuid not null, created_at timestamptz not null default clock_timestamp(),
 reason text not null check(length(reason) between 5 and 500),
 primary key(delivery_id,kind)
);
alter table pitacco_private.own_return_balance_entries enable row level security;
revoke all on pitacco_private.own_return_balance_entries from public,anon,authenticated,service_role;
-- Preserve the original authorization and record an explicit withdrawal.
create table if not exists pitacco_private.own_return_damage_withdrawals(
 delivery_id uuid primary key references pitacco_private.own_return_damage_decisions(delivery_id) on delete restrict,
 actor uuid not null, reason text not null check(length(reason) between 5 and 500),
 created_at timestamptz not null default clock_timestamp()
);
alter table pitacco_private.own_return_damage_withdrawals enable row level security;
revoke all on pitacco_private.own_return_damage_withdrawals from public,anon,authenticated,service_role;
create index if not exists own_return_balance_period on pitacco_private.own_return_balance_entries(store_id,courier_id,effective_date);
create or replace function pitacco_private.own_return_net_debit(p_store uuid,p_courier uuid,p_start date,p_end date)
returns numeric language sql stable set search_path='' as $f$
 select coalesce(sum(case when e.kind='debit' then e.cents else -e.cents end),0)/100.0
 from pitacco_private.own_return_balance_entries e where e.store_id=p_store and e.courier_id=p_courier and e.effective_date between p_start and p_end
$f$;
revoke all on function pitacco_private.own_return_net_debit(uuid,uuid,date,date) from public,anon,authenticated,service_role;
create or replace function public.pitacco_own_return_post_damage(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;v pitacco_private.own_return_damage_decisions%rowtype;e pitacco_private.own_return_balance_entries%rowtype;a uuid:=auth.uid();day date;available numeric;
begin
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery for update;
 if a is null or not found or not coalesce(public.is_store_manager(r.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into v from pitacco_private.own_return_damage_decisions where delivery_id=p_delivery;
 if not found or v.decision<>'approved_pending_posting' or r.state<>'received' or not r.damage_review_pending then raise exception 'Desconto não autorizado' using errcode='55000';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(r.store_id::text||r.courier_id::text,0));
 if exists(select 1 from pitacco_private.own_return_damage_withdrawals where delivery_id=p_delivery) then return jsonb_build_object('posted',false,'reason','authorization_withdrawn');end if;
 select * into e from pitacco_private.own_return_balance_entries where delivery_id=p_delivery and kind='debit';
 if found then return jsonb_build_object('posted',true,'reversed',exists(select 1 from pitacco_private.own_return_balance_entries where delivery_id=p_delivery and kind='reversal'),'debit_cents',e.cents);end if;
 if not exists(select 1 from public.couriers c where c.id=r.courier_id and c.store_id=r.store_id and c.fleet_type='propria') or exists(select 1 from public.orders o where o.id=r.order_id and o.receipt->>'ifood_test'='true') or exists(select 1 from pitacco_private.ifood_merchants m where m.store_id=r.store_id and m.test_only and not exists(select 1 from pitacco_private.ifood_merchants live where live.store_id=r.store_id and not live.test_only)) then return jsonb_build_object('posted',false,'reason','ineligible_scope');end if;
 day:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date;
 -- Existing payments can cover overlapping week/month/day intervals.
 -- If today's earnings were part of any recorded payment, decline automatic
 -- posting rather than guessing which day's money remains unpaid.
 if exists(select 1 from public.pitacco_courier_payouts p where p.store_id=r.store_id and p.courier_id=r.courier_id and day between p.period_start and p.period_end) then return jsonb_build_object('posted',false,'reason','period_already_paid');end if;
 select coalesce(sum(d.courier_payment),0) into available from public.deliveries d left join public.orders o on o.id=d.order_id and o.store_id=d.store_id
 where d.store_id=r.store_id and d.courier_id=r.courier_id and d.status='entregue' and d.logistics_provider='loja' and (d.updated_at at time zone 'America/Sao_Paulo')::date=day and (o.receipt->>'ifood_test') is distinct from 'true';
 available:=available+coalesce((select sum(x.amount) from public.pitacco_courier_daily_allowances x where x.store_id=r.store_id and x.courier_id=r.courier_id and x.work_date=day),0)-pitacco_private.own_return_net_debit(r.store_id,r.courier_id,day,day);
 if available<v.debit_cents/100.0 then return jsonb_build_object('posted',false,'reason','insufficient_unpaid_balance');end if;
 insert into pitacco_private.own_return_balance_entries(delivery_id,store_id,courier_id,kind,effective_date,cents,actor,reason) values(p_delivery,r.store_id,r.courier_id,'debit',day,v.debit_cents,a,v.justification);
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(r.store_id,r.order_id,a,'own_return_debit_posted',jsonb_build_object('delivery',p_delivery,'cents',v.debit_cents,'effective_date',day));
 return jsonb_build_object('posted',true,'reversed',false,'debit_cents',v.debit_cents);
end $f$;
revoke all on function public.pitacco_own_return_post_damage(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_post_damage(uuid) to authenticated;
create or replace function public.pitacco_own_return_reverse_damage(p_delivery uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;e pitacco_private.own_return_balance_entries%rowtype;a uuid:=auth.uid();j text:=btrim(coalesce(p_reason,''));
begin
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery for update;
 if a is null or not found or not coalesce(public.is_store_manager(r.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if length(j) not between 5 and 500 then raise exception 'Justificativa obrigatória' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(r.store_id::text||r.courier_id::text,0));
 select * into e from pitacco_private.own_return_balance_entries where delivery_id=p_delivery and kind='debit';
 if not found then raise exception 'Desconto não lançado' using errcode='55000';end if;
 if exists(select 1 from pitacco_private.own_return_balance_entries where delivery_id=p_delivery and kind='reversal') then return jsonb_build_object('reversed',true);end if;
 -- A settled period must not be reopened by rewriting its historical balance.
 if exists(select 1 from public.pitacco_courier_payouts p where p.store_id=r.store_id and p.courier_id=r.courier_id and e.effective_date between p.period_start and p.period_end) then
  return jsonb_build_object('reversed',false,'reason','period_already_paid');
 end if;
 insert into pitacco_private.own_return_balance_entries(delivery_id,store_id,courier_id,kind,effective_date,cents,actor,reason) values(p_delivery,r.store_id,r.courier_id,'reversal',e.effective_date,e.cents,a,j) on conflict(delivery_id,kind) do nothing;
 if found then insert into public.operation_audit(store_id,order_id,actor,action,details) values(r.store_id,r.order_id,a,'own_return_debit_reversed',jsonb_build_object('delivery',p_delivery,'cents',e.cents,'reason',j));end if;
 return jsonb_build_object('reversed',true);
end $f$;
revoke all on function public.pitacco_own_return_reverse_damage(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_reverse_damage(uuid,text) to authenticated;
create or replace function public.pitacco_own_return_withdraw_damage(p_delivery uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;a uuid:=auth.uid();j text:=btrim(coalesce(p_reason,''));
begin
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery for update;
 if a is null or not found or not coalesce(public.is_store_manager(r.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if length(j) not between 5 and 500 then raise exception 'Justificativa obrigatória' using errcode='22023';end if;
 if r.state<>'received' or not exists(select 1 from pitacco_private.own_return_damage_decisions v where v.delivery_id=p_delivery and v.decision='approved_pending_posting') then raise exception 'Autorização indisponível' using errcode='55000';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(r.store_id::text||r.courier_id::text,0));
 if exists(select 1 from pitacco_private.own_return_balance_entries where delivery_id=p_delivery and kind='debit') then raise exception 'Desconto já lançado; utilize reversão' using errcode='55000';end if;
 insert into pitacco_private.own_return_damage_withdrawals(delivery_id,actor,reason) values(p_delivery,a,j) on conflict(delivery_id) do nothing;
 if found then insert into public.operation_audit(store_id,order_id,actor,action,details) values(r.store_id,r.order_id,a,'own_return_damage_withdrawn',jsonb_build_object('delivery',p_delivery,'reason',j));end if;
 return jsonb_build_object('withdrawn',true,'posted',false);
end $f$;
revoke all on function public.pitacco_own_return_withdraw_damage(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_withdraw_damage(uuid,text) to authenticated;
-- The return list already enforces store/courier scope. Extend its projection
-- without granting direct access to the private financial ledger.
do $patch$
declare f text;anchor text:='''posted'',false) j,r.requested_at stamp';
begin
 select pg_get_functiondef('public.pitacco_own_return_list(uuid)'::regprocedure) into f;
 if strpos(f,'own_return_damage_withdrawals')>0 then return;end if;
 if strpos(f,anchor)=0 then raise exception 'Unexpected return list definition';end if;
 execute replace(f,anchor,$projection$
 'posted',exists(select 1 from pitacco_private.own_return_balance_entries e where e.delivery_id=r.delivery_id and e.kind='debit'),
 'reversed',exists(select 1 from pitacco_private.own_return_balance_entries e where e.delivery_id=r.delivery_id and e.kind='reversal'),
 'withdrawn',exists(select 1 from pitacco_private.own_return_damage_withdrawals w where w.delivery_id=r.delivery_id)) j,r.requested_at stamp
 $projection$);
end $patch$;
-- All payout inserts (including legacy paths) use the same lock and adjusted
-- balance. Existing payout rows are not rewritten; block new excess payments.
create or replace function pitacco_private.own_return_guard_payout()
returns trigger language plpgsql security definer set search_path='' as $f$
declare due numeric;deduct numeric;
begin
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(new.store_id::text||new.courier_id::text,0));
 deduct:=pitacco_private.own_return_net_debit(new.store_id,new.courier_id,new.period_start,new.period_end);
 if deduct<=0 then return new;end if;
 if exists(select 1 from public.pitacco_courier_payouts p where p.store_id=new.store_id and p.courier_id=new.courier_id and daterange(p.period_start,p.period_end,'[]')&&daterange(new.period_start,new.period_end,'[]') and (p.period_start<>new.period_start or p.period_end<>new.period_end)) then raise exception 'Período sobreposto';end if;
 select coalesce(sum(d.courier_payment),0) into due from public.deliveries d where d.store_id=new.store_id and d.courier_id=new.courier_id and d.status='entregue' and (d.updated_at at time zone 'America/Sao_Paulo')::date between new.period_start and new.period_end;
 due:=due+coalesce((select sum(a.amount) from public.pitacco_courier_daily_allowances a where a.store_id=new.store_id and a.courier_id=new.courier_id and a.work_date between new.period_start and new.period_end),0)-coalesce((select sum(p.amount) from public.pitacco_courier_payouts p where p.store_id=new.store_id and p.courier_id=new.courier_id and p.period_start>=new.period_start and p.period_end<=new.period_end),0)-deduct;
 if new.amount>round(due,2) then raise exception 'Pagamento excede saldo após descontos autorizados' using errcode='55000';end if;
 return new;
end $f$;
revoke all on function pitacco_private.own_return_guard_payout() from public,anon,authenticated,service_role;
drop trigger if exists own_return_guard_payout on public.pitacco_courier_payouts;
create trigger own_return_guard_payout before insert on public.pitacco_courier_payouts for each row execute function pitacco_private.own_return_guard_payout();
-- Read-only event lines, scoped to manager or the authenticated own courier.
create or replace function public.pitacco_own_return_financial_entries(p_store uuid,p_start date,p_end date)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a uuid:=auth.uid();c_id uuid;s_id uuid;
begin
 if a is null or p_start is null or p_end is null or p_end<p_start or p_end-p_start>366 then raise exception 'Consulta inválida' using errcode='42501';end if;
 if p_store is not null then
  if not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
  s_id:=p_store;
 else
  if not coalesce(public.pitacco_courier_session_ready(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
  select c.id,c.store_id into strict c_id,s_id from public.couriers c where c.user_id=a and c.active;
 end if;
 return coalesce((select jsonb_agg(jsonb_build_object('delivery_id',e.delivery_id,'courier_id',e.courier_id,'kind',e.kind,'effective_date',e.effective_date,'created_at',e.created_at,'cents',e.cents,'reason',e.reason,'public_number',public.pitacco_order_public_label(o.receipt,o.source)) order by e.created_at desc) from pitacco_private.own_return_balance_entries e join pitacco_private.own_delivery_returns r on r.delivery_id=e.delivery_id join public.orders o on o.id=r.order_id and o.store_id=e.store_id where e.store_id=s_id and (c_id is null or e.courier_id=c_id) and e.effective_date between p_start and p_end),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_own_return_financial_entries(uuid,date,date) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_financial_entries(uuid,date,date) to authenticated;
-- Keep legacy statement shape while including authorized posted net deductions.
do $patch$
declare f text;anchor text:='coalesce(d.earned,0)+coalesce(a.allowance,0)-coalesce(p.paid,0)';
begin
 select pg_get_functiondef('public.pitacco_courier_statement(uuid,date,date)'::regprocedure) into f;
 if strpos(f,'pitacco_private.own_return_net_debit(')>0 then return;end if;
 if strpos(f,anchor)=0 then raise exception 'Unexpected courier statement definition';end if;
 execute replace(f,anchor,anchor||'-pitacco_private.own_return_net_debit(p_store,c.id,p_start,p_end)');
end $patch$;
commit;
