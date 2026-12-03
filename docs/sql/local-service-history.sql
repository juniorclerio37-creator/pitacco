-- Staging: read-only history, preserved independently of module activation.
begin;
create index local_service_ended_history on pitacco_private.local_service_tabs(store_id,ended_at desc,id desc) where status in ('closed','cancelled');
create or replace function public.pitacco_local_service_history(p_store uuid,p_start date,p_end date,p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $history$
declare lower_bound timestamptz; upper_bound timestamptz; rows jsonb; total_count bigint;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) or p_end<p_start or p_end-p_start>90 or p_offset is null or p_offset not between 0 and 1000000 then raise exception 'Informe um período válido de até 91 dias' using errcode='22023';end if;
 lower_bound:=p_start::timestamp at time zone 'America/Sao_Paulo';
 upper_bound:=(p_end+1)::timestamp at time zone 'America/Sao_Paulo';
 select count(*) into total_count from pitacco_private.local_service_tabs t where t.store_id=p_store and t.status in ('closed','cancelled') and t.ended_at>=lower_bound and t.ended_at<upper_bound;
 select coalesce(jsonb_agg(x.row order by x.ended_at desc,x.id desc),'[]'::jsonb) into rows from (
 select t.id,t.ended_at,jsonb_build_object('tab_id',t.id,'label',t.label,'kind',case when t.table_id is null then 'comanda' else 'mesa' end,
 'status',t.status,'opened_at',t.opened_at,'ended_at',t.ended_at,'settled_amount',s.amount,'base_amount',coalesce(s.base_amount,s.amount),
 'method',s.method,'order_count',s.order_count,'confirmed_at',s.confirmed_at) row
 from pitacco_private.local_service_tabs t left join pitacco_private.local_service_settlements s on s.store_id=t.store_id and s.tab_id=t.id
 where t.store_id=p_store and t.status in ('closed','cancelled') and t.ended_at>=lower_bound and t.ended_at<upper_bound
 order by t.ended_at desc,t.id desc limit 25 offset p_offset
 ) x;
 return jsonb_build_object('rows',rows,'total_count',total_count,'offset',p_offset);
end $history$;
revoke all on function public.pitacco_local_service_history(uuid,date,date,integer) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_history(uuid,date,date,integer) to authenticated;

create or replace function public.pitacco_local_service_history_detail(p_store uuid,p_tab uuid,p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $detail$
declare t pitacco_private.local_service_tabs%rowtype; s pitacco_private.local_service_settlements%rowtype; detail jsonb;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into t from pitacco_private.local_service_tabs where id=p_tab and store_id=p_store and status in ('closed','cancelled');
 if not found then raise exception 'Comanda encerrada indisponível' using errcode='42501';end if;
 select * into s from pitacco_private.local_service_settlements where tab_id=p_tab and store_id=p_store;
 detail:=public.pitacco_local_service_tab_detail(p_store,p_tab,p_offset);
 -- Immutable settlement snapshot is distinct from current order totals, which
 -- might subsequently be affected by cancellation/refund review.
 return detail||jsonb_build_object('ended_at',t.ended_at,'settlement',case when s.tab_id is null then null else jsonb_build_object(
 'amount',s.amount,'base_amount',coalesce(s.base_amount,s.amount),'adjustment',s.amount-coalesce(s.base_amount,s.amount),'method',s.method,'order_count',s.order_count,'confirmed_at',s.confirmed_at,'price_revision',s.price_revision) end);
end $detail$;
revoke all on function public.pitacco_local_service_history_detail(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_history_detail(uuid,uuid,integer) to authenticated;
notify pgrst,'reload schema';
commit;
