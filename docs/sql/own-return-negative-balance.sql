-- Install only after the return finance ledger. No existing rows are changed.
begin;
-- A signed all-time account balance is separate from day/week/month gross earnings.
create or replace function pitacco_private.own_return_account_balance(p_store uuid,p_courier uuid)
returns numeric language sql stable set search_path='' as $f$
 select round(
 coalesce((select sum(d.courier_payment) from public.deliveries d
 left join public.orders o on o.id=d.order_id and o.store_id=d.store_id
 where d.store_id=p_store and d.courier_id=p_courier and d.status='entregue'
 and d.logistics_provider='loja' and (o.receipt->>'ifood_test') is distinct from 'true'),0)
 +coalesce((select sum(a.amount) from public.pitacco_courier_daily_allowances a
 where a.store_id=p_store and a.courier_id=p_courier and a.work_date<=(clock_timestamp() at time zone 'America/Sao_Paulo')::date),0)
 -coalesce((select sum(p.amount) from public.pitacco_courier_payouts p
 where p.store_id=p_store and p.courier_id=p_courier),0)
 -coalesce((select sum(case when e.kind='debit' then e.cents else -e.cents end)/100.0 from pitacco_private.own_return_balance_entries e
 where e.store_id=p_store and e.courier_id=p_courier),0),2)
$f$;
revoke all on function pitacco_private.own_return_account_balance(uuid,uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_own_return_post_damage(p_delivery uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;v pitacco_private.own_return_damage_decisions%rowtype;e pitacco_private.own_return_balance_entries%rowtype;a uuid:=auth.uid();day date;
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
 -- A new authorized adjustment is posted today even if the account is negative or a previous payout exists.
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
 -- Reversal is a new compensating credit dated today, never a rewrite of a paid period.
 insert into pitacco_private.own_return_balance_entries(delivery_id,store_id,courier_id,kind,effective_date,cents,actor,reason) values(p_delivery,r.store_id,r.courier_id,'reversal',(clock_timestamp() at time zone 'America/Sao_Paulo')::date,e.cents,a,j) on conflict(delivery_id,kind) do nothing;
 if found then insert into public.operation_audit(store_id,order_id,actor,action,details) values(r.store_id,r.order_id,a,'own_return_debit_reversed',jsonb_build_object('delivery',p_delivery,'cents',e.cents,'reason',j));end if;
 return jsonb_build_object('reversed',true);
end $f$;
revoke all on function public.pitacco_own_return_reverse_damage(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_reverse_damage(uuid,text) to authenticated;

-- Use the same signed balance for all payout entry points, including old clients.
-- Preserve the existing period guard as a second independent restriction.
create or replace function pitacco_private.own_return_guard_payout()
returns trigger language plpgsql security definer set search_path='' as $f$
declare available numeric; period_due numeric;
begin
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(new.store_id::text||new.courier_id::text,0));
 if not exists(select 1 from pitacco_private.own_return_balance_entries e where e.store_id=new.store_id and e.courier_id=new.courier_id) then return new;end if;
 if exists(select 1 from public.pitacco_courier_payouts p where p.store_id=new.store_id and p.courier_id=new.courier_id and daterange(p.period_start,p.period_end,'[]')&&daterange(new.period_start,new.period_end,'[]') and (p.period_start<>new.period_start or p.period_end<>new.period_end)) then raise exception 'Período sobreposto';end if;
 available:=pitacco_private.own_return_account_balance(new.store_id,new.courier_id);
 select coalesce(sum(d.courier_payment),0) into period_due from public.deliveries d left join public.orders o on o.id=d.order_id and o.store_id=d.store_id where d.store_id=new.store_id and d.courier_id=new.courier_id and d.status='entregue' and d.logistics_provider='loja' and (o.receipt->>'ifood_test') is distinct from 'true' and (d.updated_at at time zone 'America/Sao_Paulo')::date between new.period_start and new.period_end;
 period_due:=period_due+coalesce((select sum(a.amount) from public.pitacco_courier_daily_allowances a where a.store_id=new.store_id and a.courier_id=new.courier_id and a.work_date between new.period_start and new.period_end),0)-coalesce((select sum(p.amount) from public.pitacco_courier_payouts p where p.store_id=new.store_id and p.courier_id=new.courier_id and p.period_start>=new.period_start and p.period_end<=new.period_end),0);
 if new.amount>least(available,round(period_due,2)) then raise exception 'Pagamento excede saldo disponível após descontos' using errcode='55000';end if;
 return new;
end $f$;
-- Scoped read-only account projection. No raw financial ledger grants.
create or replace function public.pitacco_own_return_account_balances(p_store uuid default null)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a uuid:=auth.uid();s_id uuid;c_id uuid;
begin
 if a is null then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_store is not null then
  if not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
  s_id:=p_store;
 else
  if not coalesce(public.pitacco_courier_session_ready(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
  select c.id,c.store_id into strict c_id,s_id from public.couriers c where c.user_id=a and c.active;
 end if;
 return coalesce((select jsonb_agg(jsonb_build_object('courier_id',c.id,'balance',pitacco_private.own_return_account_balance(s_id,c.id)) order by c.id) from public.couriers c where c.store_id=s_id and c.fleet_type='propria' and (c_id is null or c.id=c_id) and not exists(select 1 from pitacco_private.ifood_merchants m where m.store_id=s_id and m.test_only and not exists(select 1 from pitacco_private.ifood_merchants live where live.store_id=s_id and not live.test_only))), '[]'::jsonb);
end $f$;
revoke all on function public.pitacco_own_return_account_balances(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_account_balances(uuid) to authenticated;
commit;
