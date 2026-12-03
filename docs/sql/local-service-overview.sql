-- Staging: manager-only local service dashboard and detailed read.
begin;
create index local_service_tabs_store_status on pitacco_private.local_service_tabs(store_id,status,opened_at,id);
create index local_service_tab_orders_tab on pitacco_private.local_service_tab_orders(store_id,tab_id,order_id);
-- A manager sees real order totals; a waiter sees only the existing chooser.
create or replace function public.pitacco_local_service_overview(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $view$
declare cfg jsonb; rows jsonb; loose jsonb;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 cfg:=public.pitacco_local_service_config(p_store);
 with open_tabs as (
  select c.id,c.table_id,c.label,c.opened_at,
   count(o.id) as orders_count,
   coalesce(sum(o.gross) filter(where o.status<>'cancelled'),0) as base_total,
   coalesce(sum(o.gross) filter(where o.status<>'cancelled' and m.order_id is null),0) as unpaid_total,
   count(o.id) filter(where o.status='cancelled') as cancelled_count,
   count(o.id) filter(where m.order_id is not null) as recorded_payments
  from pitacco_private.local_service_tabs c
  left join pitacco_private.local_service_tab_orders l on l.store_id=c.store_id and l.tab_id=c.id
  left join public.orders o on o.id=l.order_id and o.store_id=l.store_id
  left join public.manual_payments m on m.order_id=o.id and m.store_id=o.store_id
  where c.store_id=p_store and c.status='open' group by c.id
 )
 select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'label',t.label,'tab_id',c.id,'opened_at',c.opened_at,'orders_count',coalesce(c.orders_count,0),'base_total',coalesce(c.base_total,0),'unpaid_total',coalesce(c.unpaid_total,0),'cancelled_count',coalesce(c.cancelled_count,0),'recorded_payments',coalesce(c.recorded_payments,0)) order by t.label,t.id),'[]'::jsonb)
 into rows from pitacco_private.local_service_tables t left join open_tabs c on c.table_id=t.id where t.store_id=p_store and t.active;
 select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'label',c.label,'tab_id',c.id,'opened_at',c.opened_at,'orders_count',x.orders_count,'base_total',x.base_total,'unpaid_total',x.unpaid_total,'cancelled_count',x.cancelled_count,'recorded_payments',x.recorded_payments) order by c.opened_at,c.id),'[]'::jsonb)
 into loose from pitacco_private.local_service_tabs c cross join lateral (
 select count(o.id) orders_count,coalesce(sum(o.gross) filter(where o.status<>'cancelled'),0) base_total,
 coalesce(sum(o.gross) filter(where o.status<>'cancelled' and m.order_id is null),0) unpaid_total,
 count(o.id) filter(where o.status='cancelled') cancelled_count,count(o.id) filter(where m.order_id is not null) recorded_payments
 from pitacco_private.local_service_tab_orders l join public.orders o on o.id=l.order_id and o.store_id=l.store_id
 left join public.manual_payments m on m.order_id=o.id and m.store_id=o.store_id where l.store_id=p_store and l.tab_id=c.id
 ) x where c.store_id=p_store and c.status='open' and c.table_id is null;
 return jsonb_build_object('enabled',cfg->'enabled','tables',rows,'standalone',loose);
end $view$;
revoke all on function public.pitacco_local_service_overview(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_overview(uuid) to authenticated;

create or replace function public.pitacco_local_service_tab_detail(p_store uuid,p_tab uuid,p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $detail$
declare target pitacco_private.local_service_tabs%rowtype; rows jsonb; totals jsonb;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_offset is null or p_offset<0 then raise exception 'Página inválida' using errcode='22023';end if;
 select * into target from pitacco_private.local_service_tabs where id=p_tab and store_id=p_store;
 if not found then raise exception 'Comanda indisponível' using errcode='42501';end if;
 select jsonb_build_object('orders_count',count(o.id),'base_total',coalesce(sum(o.gross) filter(where o.status<>'cancelled'),0),
 'unpaid_total',coalesce(sum(o.gross) filter(where o.status<>'cancelled' and m.order_id is null),0),'recorded_payments',count(o.id) filter(where m.order_id is not null))
 into totals from pitacco_private.local_service_tab_orders l join public.orders o on o.id=l.order_id and o.store_id=l.store_id
 left join public.manual_payments m on m.order_id=o.id and m.store_id=o.store_id where l.store_id=p_store and l.tab_id=p_tab;
 select coalesce(jsonb_agg(x.row order by x.created_at,x.id),'[]'::jsonb) into rows from (
 select o.id,o.created_at,jsonb_build_object('id',o.id,'created_at',o.created_at,'status',o.status,'preparation_status',o.preparation_status,'total',o.gross,'paid',m.order_id is not null,'items',coalesce(o.receipt->'items','[]'::jsonb),'notes',o.receipt->>'notes') row
 from pitacco_private.local_service_tab_orders l join public.orders o on o.id=l.order_id and o.store_id=l.store_id
 left join public.manual_payments m on m.order_id=o.id and m.store_id=o.store_id
 where l.store_id=p_store and l.tab_id=p_tab order by o.created_at,o.id limit 25 offset p_offset
 ) x;
 return jsonb_build_object('id',target.id,'label',target.label,'status',target.status,'opened_at',target.opened_at,'orders',rows,'offset',p_offset)||totals;
end $detail$;
revoke all on function public.pitacco_local_service_tab_detail(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_tab_detail(uuid,uuid,integer) to authenticated;

-- Allow the existing safe empty-tab cancellation only. No financial close yet.
create or replace function public.pitacco_local_service_cancel_empty(p_store uuid,p_tab uuid)
returns void language plpgsql security definer set search_path='' as $cancel$
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform pitacco_private.local_service_cancel_empty_tab(p_store,p_tab);
end $cancel$;
revoke all on function public.pitacco_local_service_cancel_empty(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_cancel_empty(uuid,uuid) to authenticated;
notify pgrst,'reload schema';
commit;
