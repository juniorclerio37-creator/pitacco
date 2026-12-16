-- Aggregate diagnostics only. No mutation, identifiers, customer information or credentials.
begin read only;
set local statement_timeout='15s';
select 'own' as journal,j.action,j.state,
 case when o.status='cancelled' then 'order_cancelled'
 when d.status='entregue' then 'delivery_completed'
 when d.status='cancelada' then 'delivery_cancelled'
 when o.preparation_status='completed' then 'order_completed'
 else 'not_terminal' end as local_state,
 count(*) as quantity,min(j.reserved_at)::date as oldest,max(j.reserved_at)::date as newest
 from pitacco_private.food99_production_own_journal j
 join public.orders o on o.id=j.order_id and o.store_id=j.store_id
 join public.deliveries d on d.id=j.delivery_id and d.store_id=j.store_id
 where j.state in ('reserved','acknowledged','uncertain','review')
 group by 1,2,3,4 order by 2,3,4;
select 'merchant' as journal,j.action,j.state,
 case when o.status='cancelled' then 'order_cancelled'
 when o.preparation_status='completed' then 'order_completed' else 'not_terminal' end as local_state,
 count(*) as quantity,min(j.created_at)::date as oldest,max(j.created_at)::date as newest
 from pitacco_private.food99_production_actions j
 join public.orders o on o.id=j.order_id and o.store_id=j.store_id
 where j.state in ('queued','reserved','acknowledged','uncertain','review')
 group by 1,2,3,4 order by 2,3,4;
rollback;
