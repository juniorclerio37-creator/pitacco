-- Staging only. A rate takes effect at the next Wednesday 00:00 Sao Paulo,
-- never reprices sales already made or rewrites issued invoices.
-- Append-only history supports an explicit store override or return to default.
create table pitacco_private.flex_rate_history(
 id bigint generated always as identity primary key,
 store_id uuid references public.stores(id) on delete restrict,
 effective_from date not null check(extract(isodow from effective_from)=3),
 rate_bps integer check(rate_bps between 1 and 10000),
 actor_id uuid not null,
 reason text not null check(char_length(btrim(reason)) between 3 and 500),
 created_at timestamptz not null default clock_timestamp(),
 check(store_id is not null or rate_bps is not null)
);
alter table pitacco_private.flex_rate_history enable row level security;
revoke all on pitacco_private.flex_rate_history from public,anon,authenticated,service_role;
create index flex_rate_history_lookup on pitacco_private.flex_rate_history(store_id,effective_from desc,id desc);
create or replace function pitacco_private.flex_cycle_rate(p_store uuid,p_period_end date,p_contract_rate integer)
returns integer language sql stable set search_path='' as $rate$
 select coalesce(
  (select h.rate_bps from pitacco_private.flex_rate_history h where h.store_id=p_store and h.effective_from<=p_period_end-7 order by h.effective_from desc,h.id desc limit 1),
  (select h.rate_bps from pitacco_private.flex_rate_history h where h.store_id is null and h.effective_from<=p_period_end-7 order by h.effective_from desc,h.id desc limit 1),
  p_contract_rate
 );
$rate$;
revoke all on function pitacco_private.flex_cycle_rate(uuid,date,integer) from public,anon,authenticated,service_role;
-- Internal primitive only; no new public mutation endpoint until the
-- catalogue/signup, contract display, billing and owner controls are integrated.
create or replace function pitacco_private.schedule_flex_rate(p_store uuid,p_rate integer,p_reason text)
returns date language plpgsql security definer set search_path='' as $schedule$
declare today_br date:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date; start_day date;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) or coalesce(auth.jwt()->>'aal','')<>'aal2' then
  raise exception 'Sem permissão ou segundo fator' using errcode='42501';
 end if;
 if (p_store is null and p_rate is null) or (p_rate is not null and p_rate not between 1 and 10000) or char_length(btrim(coalesce(p_reason,''))) not between 3 and 500 then
  raise exception 'Taxa ou motivo inválido' using errcode='22023';
 end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 if p_store is not null and not exists(select 1 from pitacco_private.commercial_contracts c where c.store_id=p_store and c.plan_code='free' and c.effective_from<=today_br and (c.valid_from_at is null or c.valid_from_at<=now()) and (c.valid_until_at is null or c.valid_until_at>now())) then
  raise exception 'Estabelecimento sem contrato Flex vigente' using errcode='22023';
 end if;
 start_day:=today_br+(7-((extract(isodow from today_br)::integer-3+7)%7));
 insert into pitacco_private.flex_rate_history(store_id,effective_from,rate_bps,actor_id,reason)
 values(p_store,start_day,p_rate,auth.uid(),btrim(p_reason));
 return start_day;
end $schedule$;
revoke all on function pitacco_private.schedule_flex_rate(uuid,integer,text) from public,anon,authenticated,service_role;
-- Intentionally not applied to the billing functions in this first overlay.
-- Until integration is complete, this table cannot affect any invoice.
