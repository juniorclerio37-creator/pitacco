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
declare today_br date; start_day date;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) or coalesce(auth.jwt()->>'aal','')<>'aal2' then
  raise exception 'Sem permissão ou segundo fator' using errcode='42501';
 end if;
 if (p_store is null and p_rate is null) or (p_rate is not null and p_rate not between 1 and 10000) or char_length(btrim(coalesce(p_reason,''))) not between 3 and 500 then
  raise exception 'Taxa ou motivo inválido' using errcode='22023';
 end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 today_br:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date;
 if p_store is not null and not exists(select 1 from pitacco_private.commercial_contracts c where c.store_id=p_store and c.plan_code='free' and c.effective_from<=today_br and (c.valid_from_at is null or c.valid_from_at<=now()) and (c.valid_until_at is null or c.valid_until_at>now())) then
  raise exception 'Estabelecimento sem contrato Flex vigente' using errcode='22023';
 end if;
 start_day:=today_br+(7-((extract(isodow from today_br)::integer-3+7)%7));
 insert into pitacco_private.flex_rate_history(store_id,effective_from,rate_bps,actor_id,reason)
 values(p_store,start_day,p_rate,auth.uid(),btrim(p_reason));
 return start_day;
end $schedule$;
revoke all on function pitacco_private.schedule_flex_rate(uuid,integer,text) from public,anon,authenticated,service_role;
-- Apply after the local-service and reversal overlays. Resolve the rate from
-- the beginning of the original cycle in both paths; never from today's rate.
do $patch$
declare d text; a text; b text;
begin
 d:=pg_get_functiondef('pitacco_private.commercial_amount_calculate(uuid,date)'::regprocedure);
 a:='period_end:=period_start+7;';
 if strpos(d,a)=0 then raise exception 'Flex preview cycle anchor changed';end if;
 d:=replace(d,a,a||E'\n if c.plan_code=''free'' then rate:=pitacco_private.flex_cycle_rate(p_store,period_end,rate);end if;');
 execute d;
 d:=pg_get_functiondef('pitacco_private.refresh_flex_commission_closings()'::regprocedure);
 a:='round(base::numeric*(c.terms->>''commission_basis_points'')::int/10000)::bigint';
 b:='''base_cents'',base,';
 if strpos(d,a)=0 or strpos(d,b)=0 then raise exception 'Flex closing rate anchors changed';end if;
 d:=replace(d,a,'round(base::numeric*pitacco_private.flex_cycle_rate(c.store_id,wed,(c.terms->>''commission_basis_points'')::int)/10000)::bigint');
 d:=replace(d,b,b||'''commission_basis_points'',pitacco_private.flex_cycle_rate(c.store_id,wed,(c.terms->>''commission_basis_points'')::int),');
 execute d;
 d:=pg_get_functiondef('pitacco_private.capture_flex_invoice_review_baseline()'::regprocedure);
 a:='rate_value:=(c.terms->>''commission_basis_points'')::int;';
 if strpos(d,a)=0 then raise exception 'Flex adjustment snapshot rate anchor changed';end if;
 d:=replace(d,a,'rate_value:=pitacco_private.flex_cycle_rate(c.store_id,new.period_end,(c.terms->>''commission_basis_points'')::int);');
 execute d;
end $patch$;



-- Owner-only control model. Pending rates are explicitly distinct from the
-- rate applicable to the running cycle. No direct table grants.
create or replace function public.pitacco_owner_flex_rate_settings(p_store uuid default null)
returns jsonb language plpgsql stable security definer set search_path='' as $settings$
declare today_br date:=(now() at time zone 'America/Sao_Paulo')::date; wed date; fallback integer; global_fallback integer; current_override integer; next_override integer;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 wed:=today_br-((extract(isodow from today_br)::integer-3+7)%7);
 select (x->>'commission_basis_points')::int into global_fallback from public.pitacco_plan_catalog_signal s join pitacco_private.plan_catalog_versions v on v.revision=s.revision cross join lateral jsonb_array_elements(v.plans) x where s.singleton and x->>'code'='free';
 if p_store is not null then
  select (c.terms->>'commission_basis_points')::int into fallback from pitacco_private.commercial_contracts c where c.store_id=p_store and c.plan_code='free' and c.effective_from<=today_br and (c.valid_from_at is null or c.valid_from_at<=now()) and (c.valid_until_at is null or c.valid_until_at>now()) order by c.effective_from desc,c.valid_from_at desc nulls last,c.id limit 1;
  if not found then raise exception 'Estabelecimento sem contrato Flex vigente' using errcode='22023';end if;
  select h.rate_bps into current_override from pitacco_private.flex_rate_history h where h.store_id=p_store and h.effective_from<=wed order by h.effective_from desc,h.id desc limit 1;
  select h.rate_bps into next_override from pitacco_private.flex_rate_history h where h.store_id=p_store and h.effective_from<=wed+7 order by h.effective_from desc,h.id desc limit 1;
 else fallback:=global_fallback;end if;
 return jsonb_build_object('store_id',p_store,'current_bps',pitacco_private.flex_cycle_rate(p_store,wed+7,fallback),'next_bps',pitacco_private.flex_cycle_rate(p_store,wed+14,fallback),'current_override_bps',current_override,'next_override_bps',next_override,'current_default_bps',pitacco_private.flex_cycle_rate(null,wed+7,global_fallback),'next_default_bps',pitacco_private.flex_cycle_rate(null,wed+14,global_fallback),'next_effective_from',wed+7,'scope_version',coalesce((select max(h.id) from pitacco_private.flex_rate_history h where h.store_id is not distinct from p_store),0));
end $settings$;
-- Explicit MFA and optimistic scope version prevent silent overwrites by
-- another administrative session. Only enabled in the isolated staging suite.
create or replace function public.pitacco_owner_schedule_flex_rate(p_store uuid,p_rate_bps integer,p_expected bigint,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $change$
declare start_day date; version_id bigint;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) or coalesce(auth.jwt()->>'aal','')<>'aal2' then raise exception 'Sem permissão ou segundo fator' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 select coalesce(max(h.id),0) into version_id from pitacco_private.flex_rate_history h where h.store_id is not distinct from p_store;
 if p_expected is distinct from version_id then raise exception 'Taxa alterada por outra sessão. Atualize a consulta.' using errcode='40001';end if;
 start_day:=pitacco_private.schedule_flex_rate(p_store,p_rate_bps,p_reason);
 return jsonb_build_object('effective_from',start_day,'rate_bps',p_rate_bps,'store_id',p_store);
end $change$;
revoke all on function public.pitacco_owner_flex_rate_settings(uuid),public.pitacco_owner_schedule_flex_rate(uuid,integer,bigint,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_flex_rate_settings(uuid),public.pitacco_owner_schedule_flex_rate(uuid,integer,bigint,text) to authenticated;
-- The owner subscription list displays the same effective rate as the live
-- snapshot rather than the original terms percentage.
do $owner_view$
declare d text; a text:='(commercial.terms->>''commission_basis_points'')::integer';
begin
 d:=pg_get_functiondef('public.pitacco_owner_subscription_details()'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Owner subscription rate anchor changed';end if;
 execute replace(d,a,'case when commercial.plan_code=''free'' then pitacco_private.flex_cycle_rate(s.id,(now() at time zone ''America/Sao_Paulo'')::date+(7-((extract(isodow from now() at time zone ''America/Sao_Paulo'')::integer-3+7)%7)),(commercial.terms->>''commission_basis_points'')::integer) else (commercial.terms->>''commission_basis_points'')::integer end');
end $owner_view$;
notify pgrst,'reload schema';
