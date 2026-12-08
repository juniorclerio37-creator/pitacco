-- #321: isolated policy foundation, not a production rollout.
-- Inputs must be constructed server-side from three complete, reconciled civil
-- months of eligible sales. Never accept these inputs directly from a merchant.
-- No billing mutation or public RPC; requests, consent and scheduling are separate.
create or replace function pitacco_private.flex_negotiation_policy(
 p_months bigint[],p_current_bps integer,p_relationship_days integer,
 p_overdue boolean,p_days_since_request integer,p_open_request boolean,
 p_proposed_bps integer default null,p_exception_reason text default null)
returns jsonb language plpgsql immutable set search_path='' as $policy$
declare total numeric; average_cents numeric; suggestion integer;
 eligible boolean; can_offer boolean; exceptional boolean; complete boolean;
begin
 if p_current_bps is null or p_current_bps not between 1 and 10000
 or p_relationship_days is null or p_relationship_days<0
 or p_overdue is null or p_open_request is null
 or (p_days_since_request is not null and p_days_since_request<0) then
  raise exception 'Dados de elegibilidade inválidos' using errcode='22023';
 end if;
 complete:=coalesce(array_ndims(p_months)=1 and cardinality(p_months)=3,false);
 if complete then
  complete:=not exists(select 1 from unnest(p_months) as m(cents) where cents is null or cents<0);
 end if;
 if complete then
  select sum(cents::numeric) into total from unnest(p_months) as m(cents);
  average_cents:=total/3;
  -- Compare sums exactly, not displayed averages rounded to cents.
  suggestion:=case when total>2400000 then 75 when total>1800000 then 100 when total>1500000 then 120 else null end;
  if suggestion>=p_current_bps then suggestion:=null;end if;
 end if;
 eligible:=complete and coalesce(total>1500000,false)
  and p_relationship_days>=30 and not p_overdue and not p_open_request
  and (p_days_since_request is null or p_days_since_request>=30);
 exceptional:=coalesce(p_proposed_bps=75 and total<=2400000,false);
 -- Suggestions are not grants. The floor requires real sales above 5k.
 -- Exception approval must be separately authorized by a platform owner.
 can_offer:=eligible and p_proposed_bps is not null
  and p_proposed_bps>=75 and p_proposed_bps<p_current_bps
  and (not exceptional or char_length(btrim(coalesce(p_exception_reason,''))) between 3 and 500);
 return jsonb_build_object('complete_history',complete,'average_cents',average_cents,
  'eligible',eligible,'suggested_bps',suggestion,'minimum_bps',75,
  'proposal_eligible',can_offer,'requires_exception',exceptional,
  'relationship_ok',p_relationship_days>=30,'financial_ok',not p_overdue,
  'cooldown_ok',p_days_since_request is null or p_days_since_request>=30,
  'no_open_request',not p_open_request);
end $policy$;
revoke all on function pitacco_private.flex_negotiation_policy(bigint[],integer,integer,boolean,integer,boolean,integer,text) from public,anon,authenticated,service_role;

-- Both boundaries are Wednesdays. A condition must not expire mid-cycle.
-- A nominal duration ends on the first Wednesday on or after that duration.
-- Return the actual dates for the proposal to display before merchant consent.
create or replace function pitacco_private.flex_negotiation_dates(p_today date,p_duration integer)
returns jsonb language plpgsql immutable set search_path='' as $dates$
declare start_day date; end_day date; target date;
begin
 if p_today is null or not isfinite(p_today) or (p_duration is not null and p_duration not in (30,60,90)) then
  raise exception 'Vigência inválida' using errcode='22023';
 end if;
 start_day:=p_today+(7-((extract(isodow from p_today)::integer-3+7)%7));
 if p_duration is not null then
  target:=start_day+p_duration;
  end_day:=target+((3-extract(isodow from target)::integer+7)%7);
 end if;
 return jsonb_build_object('effective_from',start_day,'effective_until_exclusive',end_day,'duration_days',p_duration);
end $dates$;
revoke all on function pitacco_private.flex_negotiation_dates(date,integer) from public,anon,authenticated,service_role;
