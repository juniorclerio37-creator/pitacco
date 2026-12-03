-- Prospective weekly commission rates, isolated from invoices and contract snapshots.
begin;
create table pitacco_private.flex_rate_changes(
 id bigint generated always as identity primary key,
 contract_id uuid not null references pitacco_private.commercial_contracts(id),
 period_start date not null check(extract(isodow from period_start)=3),
 basis_points integer not null check(basis_points between 0 and 10000),
 actor_id uuid not null, reason text not null check(length(btrim(reason)) between 5 and 500),
 created_at timestamptz not null default now()
);
create index flex_rate_changes_lookup on pitacco_private.flex_rate_changes(contract_id,period_start desc,id desc);
alter table pitacco_private.flex_rate_changes enable row level security;
revoke all on pitacco_private.flex_rate_changes from public,anon,authenticated;
create function pitacco_private.flex_week_rate(p_contract uuid,p_start date,p_default integer)
returns integer language sql stable set search_path='' as $$
 select coalesce((select basis_points from pitacco_private.flex_rate_changes
 where contract_id=p_contract and period_start<=p_start order by period_start desc,id desc limit 1),p_default)
$$;
revoke all on function pitacco_private.flex_week_rate(uuid,date,integer) from public,anon,authenticated;
do $patch$
declare f text; old text:='round(base::numeric*(c.terms->>''commission_basis_points'')::int/10000)::bigint';
begin
 select pg_get_functiondef('pitacco_private.refresh_flex_commission_closings()'::regprocedure) into f;
 if position(old in f)=0 then raise exception 'Unexpected Flex closing definition';end if;
 execute replace(f,old,'round(base::numeric*pitacco_private.flex_week_rate(c.id,wed-7,(c.terms->>''commission_basis_points'')::int)/10000)::bigint');
 select pg_get_functiondef('pitacco_private.commercial_amount_calculate(uuid,date)'::regprocedure) into f;
 old:='period_end:=period_start+7;';
 if position(old in f)=0 then raise exception 'Unexpected commercial preview definition';end if;
 execute replace(f,old,old||' if c.plan_code=''free'' then rate:=pitacco_private.flex_week_rate(c.id,period_start,rate);end if;');
end $patch$;

create function public.pitacco_owner_schedule_flex_rate(p_store uuid,p_basis_points integer,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare c pitacco_private.commercial_contracts%rowtype; today date:=(now() at time zone 'America/Sao_Paulo')::date; start_day date; current_day date;
begin
 if auth.uid() is null or not public.pitacco_is_platform_owner() then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_basis_points is null or p_basis_points not between 0 and 10000 or length(btrim(coalesce(p_reason,''))) not between 5 and 500 then raise exception 'Informe uma taxa entre 0 e 100% e uma justificativa.' using errcode='22023';end if;
 perform 1 from public.stores where id=p_store for update;
 if not found then raise exception 'Estabelecimento indisponível';end if;
 current_day:=today-((extract(isodow from today)::int-3+7)%7);
 start_day:=current_day+7;
 select * into c from pitacco_private.commercial_contracts where store_id=p_store and plan_code='free'
 and effective_from<=today and (valid_from_at is null or valid_from_at<=now())
 and (valid_until_at is null or valid_until_at>now()) order by effective_from desc,created_at desc limit 1 for update;
 if not found then raise exception 'Somente contratos Flex ativos podem receber uma taxa personalizada.';end if;
 if c.valid_until_at is not null and c.valid_until_at<=start_day::timestamp at time zone 'America/Sao_Paulo' then raise exception 'O contrato termina antes da próxima vigência.';end if;
 insert into pitacco_private.flex_rate_changes(contract_id,period_start,basis_points,actor_id,reason)
 values(c.id,start_day,p_basis_points,auth.uid(),btrim(p_reason));
 return jsonb_build_object('effective_from',start_day,'basis_points',p_basis_points,'current_basis_points',pitacco_private.flex_week_rate(c.id,current_day,(c.terms->>'commission_basis_points')::int));
end $$;
revoke all on function public.pitacco_owner_schedule_flex_rate(uuid,integer,text) from public,anon,authenticated;
grant execute on function public.pitacco_owner_schedule_flex_rate(uuid,integer,text) to authenticated;

create function public.pitacco_live_commission(p_store uuid default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare today date:=(now() at time zone 'America/Sao_Paulo')::date; wed date; rows jsonb; total jsonb; history jsonb; closed jsonb;
begin
 if auth.uid() is null or not (public.pitacco_is_platform_owner() or (p_store is not null and public.is_store_manager(p_store))) then raise exception 'Sem permissão' using errcode='42501';end if;
 wed:=today-((extract(isodow from today)::int-3+7)%7);
 with contracts as (
 select c.*,s.name store_name,
 greatest(wed::timestamp at time zone 'America/Sao_Paulo',c.effective_from::timestamp at time zone 'America/Sao_Paulo',c.valid_from_at) lo,
 least((wed+7)::timestamp at time zone 'America/Sao_Paulo',coalesce(c.valid_until_at,'infinity'::timestamptz),now()) hi,
 pitacco_private.flex_week_rate(c.id,wed,(c.terms->>'commission_basis_points')::int) rate,
 (c.valid_until_at is null or c.valid_until_at>now()) and (c.valid_from_at is null or c.valid_from_at<=now()) active
 from pitacco_private.commercial_contracts c join public.stores s on s.id=c.store_id
 where c.plan_code='free' and c.effective_from<=today and (c.valid_from_at is null or c.valid_from_at<=now())
 and (c.valid_until_at is null or c.valid_until_at>wed::timestamp at time zone 'America/Sao_Paulo')
 and (p_store is null or c.store_id=p_store)
 ), amounts as (
 select c.*,a.* from contracts c cross join lateral (
 select coalesce(sum(b.cents) filter(where b.done),0)::bigint base_cents,
 count(*) filter(where b.done and b.cents is null) unresolved_orders,
 count(*) filter(where b.done) eligible_orders,
 count(*) filter(where not b.done) unfinished_orders,
 coalesce(sum(b.cents) filter(where not b.done),0)::bigint pending_base_cents,
 count(*) filter(where not b.done and b.cents is null) pending_unknown,
 coalesce(sum(b.cents) filter(where b.done and b.created_at>=today::timestamp at time zone 'America/Sao_Paulo'),0)::bigint today_base_cents,
 count(*) filter(where b.done and b.cents is null and b.created_at>=today::timestamp at time zone 'America/Sao_Paulo') today_unknown
 from (
 select o.created_at,pitacco_private.commission_product_base(o.receipt) cents,
 (o.status='accepted' and (coalesce(o.preparation_status,'')='completed' or exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status='entregue'))) done
 from public.orders o where o.store_id=c.store_id and (o.source='proprio' or c.terms->>'commission_scope'='all_sales')
 and o.status in ('pending','accepted') and o.created_at>=c.lo and o.created_at<c.hi
 and coalesce(o.receipt->>'is_test','false')='false' and coalesce(o.receipt->>'test','false')='false' and coalesce(o.receipt->>'ifood_test','false')='false'
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status='cancelada')
 ) b
 ) a
 ), summaries as (
 select id contract_id,store_id,store_name,active,rate basis_points,base_cents,eligible_orders,unresolved_orders,unfinished_orders,pending_unknown,
 round(base_cents::numeric*rate/10000)::bigint known_commission_cents,
 case when unresolved_orders=0 then round(base_cents::numeric*rate/10000)::bigint end commission_cents,
 case when pending_unknown=0 then round(pending_base_cents::numeric*rate/10000)::bigint end pending_commission_cents,
 case when today_unknown=0 then round(today_base_cents::numeric*rate/10000)::bigint end today_commission_cents,
 case when active then (select jsonb_build_object('effective_from',r.period_start,'basis_points',r.basis_points) from pitacco_private.flex_rate_changes r where r.contract_id=amounts.id and r.period_start>wed order by r.period_start,r.id desc limit 1) end scheduled_rate
 from amounts
 )
 select coalesce((select jsonb_agg(to_jsonb(x) order by x.known_commission_cents desc,x.store_name) from (select * from summaries order by known_commission_cents desc,store_name limit 100) x),'[]'::jsonb),
 jsonb_build_object('contracts',count(*),'base_cents',coalesce(sum(base_cents),0),'known_commission_cents',coalesce(sum(known_commission_cents),0),'unresolved_orders',coalesce(sum(unresolved_orders),0),'unfinished_orders',coalesce(sum(unfinished_orders),0),
 'commission_cents',case when coalesce(sum(unresolved_orders),0)=0 then coalesce(sum(commission_cents),0) end,
 'pending_commission_cents',case when coalesce(sum(pending_unknown),0)=0 then coalesce(sum(pending_commission_cents),0) end,
 'today_commission_cents',case when count(today_commission_cents)=count(*) then coalesce(sum(today_commission_cents),0) end)
 into rows,total from summaries;
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into closed from (
 select i.id,i.store_id,i.amount_cents,i.due_at,i.period_start,i.period_end
 from pitacco_private.commercial_invoices i where i.kind='commission' and i.period_end=wed and (p_store is null or i.store_id=p_store)
 order by i.due_at,i.id limit 100
 ) x;
 if p_store is not null then
 select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into history from (
 select r.period_start,r.basis_points,r.created_at,case when public.pitacco_is_platform_owner() then r.reason end reason
 from pitacco_private.flex_rate_changes r join pitacco_private.commercial_contracts c on c.id=r.contract_id
 where c.store_id=p_store order by r.id desc limit 30
 ) x;
 end if;
 return jsonb_build_object('period_start',wed,'period_end_exclusive',wed+7,'due_at',((wed+7)+time '23:59') at time zone 'America/Sao_Paulo','observed_at',now(),'rows',rows,'total',total,'closed_invoices',closed,'rate_history',coalesce(history,'[]'::jsonb));
end $$;
revoke all on function public.pitacco_live_commission(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_live_commission(uuid) to authenticated;
commit;
