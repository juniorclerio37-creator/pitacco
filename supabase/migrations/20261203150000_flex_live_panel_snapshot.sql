-- Read-only, canonical current-cycle accrual and actual order gate, shared by all panels.
-- No new billing writes, payment confirmations or blocking policy.
create or replace function pitacco_private.flex_live_snapshot(p_store uuid)
returns jsonb language sql stable security definer set search_path='' as $snapshot$
 select jsonb_build_object('preview',pitacco_private.commercial_amount_calculate(p_store,null),
 'gate',pitacco_private.control_store_order_gate(p_store),
 'notice',public.pitacco_store_commercial_block_status(p_store));
$snapshot$;
revoke all on function pitacco_private.flex_live_snapshot(uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_flex_store_live(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $store$
begin
 if auth.uid() is null or p_store is null or not coalesce(public.pitacco_is_platform_owner() or public.is_store_manager(p_store),false)
 then raise exception 'Sem permissão' using errcode='42501';end if;
 return pitacco_private.flex_live_snapshot(p_store);
end $store$;
create or replace function public.pitacco_owner_flex_live(p_store uuid default null,p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $owner$
declare result jsonb;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_page is null or p_page not between 0 and 100000 then raise exception 'Página inválida' using errcode='22023';end if;
 with current_contracts as (
  select distinct on(c.store_id) c.store_id,c.plan_code
  from pitacco_private.commercial_contracts c
  left join pitacco_private.fixo_prepaid_state fp on fp.contract_id=c.id
  where (p_store is null or c.store_id=p_store)
  and c.effective_from<=(now() at time zone 'America/Sao_Paulo')::date
  and (c.valid_from_at is null or c.valid_from_at<=now()) and (c.valid_until_at is null or c.valid_until_at>now())
  and (fp.contract_id is null or fp.first_trial_grace or fp.activated_at is not null)
  order by c.store_id,c.effective_from desc,c.valid_from_at desc nulls last,c.id
 ), snapshots as materialized (
  select s.id as store_id,s.name,pitacco_private.flex_live_snapshot(s.id) as j from current_contracts c join public.stores s on s.id=c.store_id where c.plan_code='free'
 ), rows as materialized (
  select store_id,name,j->'preview' as preview,j->'gate' as gate,j->'notice' as notice,
  (j->'preview'->>'commission_cents')::bigint as cents
  from snapshots
 ), page as (select store_id,name,preview,gate,notice from rows order by name,store_id limit 25 offset p_page*25)
 select jsonb_build_object('store_count',(select count(*) from rows),
 'known_total_cents',(select coalesce(sum(cents),0) from rows),
 'total_cents',(select case when count(*) filter(where cents is null)>0 then null else coalesce(sum(cents),0) end from rows),
 'unresolved_stores',(select count(*) from rows where cents is null),
 'has_more',(select count(*)>(p_page::bigint+1)*25 from rows),
 'rows',(select coalesce(jsonb_agg(to_jsonb(page) order by name,store_id),'[]'::jsonb) from page))
 into result;
 return result;
end $owner$;
revoke all on function public.pitacco_flex_store_live(uuid),public.pitacco_owner_flex_live(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_flex_store_live(uuid),public.pitacco_owner_flex_live(uuid,integer) to authenticated;
-- Newly registered Flex stores accrue from the exact signup instant.
-- No backfill of old contracts, no change to Fixo trial, renewal or due date.
do $signup$
declare d text; a text:='insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by)';
 b text:='values(s,rev,p_plan,(now() at time zone ''America/Sao_Paulo'')::date,offer,u)';
begin
 select pg_get_functiondef('public.pitacco_register_store_plan(text,text,text,text)'::regprocedure) into d;
 if strpos(d,a)=0 or strpos(d,b)=0 then raise exception 'Signup contract signature changed; review before deployment';end if;
 d:=replace(d,a,'insert into pitacco_private.commercial_contracts(store_id,revision,plan_code,effective_from,terms,assigned_by,valid_from_at)');
 d:=replace(d,b,'values(s,rev,p_plan,(now() at time zone ''America/Sao_Paulo'')::date,offer,u,case when p_plan=''free'' then now() else null end)');
 execute d;
end $signup$;

notify pgrst,'reload schema';
