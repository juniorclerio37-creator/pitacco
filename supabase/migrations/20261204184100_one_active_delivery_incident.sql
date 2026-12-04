-- One active incident per order (or per delivery when no order exists).
-- Do not silently close historic duplicates. Reconcile them before applying this migration.
begin;
create unique index pitacco_one_live_incident_per_order
 on public.pitacco_delivery_incidents (coalesce(order_id,delivery_id))
 where state in ('open','acknowledged');
create or replace function public.pitacco_report_delivery_incident(p_delivery uuid,p_kind text)
returns uuid language plpgsql security definer set search_path='' as $$
declare d public.deliveries%rowtype; i uuid; pos public.courier_positions%rowtype;
begin
 if auth.uid() is null or not public.pitacco_courier_session_ready() then raise exception 'Sessão do entregador inválida' using errcode='42501';end if;
 select src.* into d from public.deliveries src join public.couriers c on c.id=src.courier_id
 where src.id=p_delivery and c.active and c.user_id=auth.uid() and src.logistics_provider='loja' and (c.store_id=src.store_id or public.pitacco_courier_test_access(c.id,src.store_id)) for update of src;
 if not found then raise exception 'Entrega não atribuída' using errcode='42501';end if;
 if d.status not in ('atribuida','aceita','retirada') then raise exception 'Entrega não está ativa';end if;
 if p_kind='customer_missing' and (d.status<>'retirada' or d.arrived_at is null) then raise exception 'Registre primeiro a chegada';end if;
 if p_kind is null or p_kind not in ('customer_missing','wrong_address','payment','customer_refused','code','vehicle','system_error','other') then raise exception 'Ocorrência inválida';end if;
 select id into i from public.pitacco_delivery_incidents where delivery_id=d.id and state in ('open','acknowledged');
 if found then return i;end if;
 select * into pos from public.courier_positions where courier_id=d.courier_id and observed_at>now()-interval '2 minutes';
 insert into public.pitacco_delivery_incidents(delivery_id,store_id,order_id,courier_id,kind,actor,latitude,longitude)
 values(d.id,d.store_id,d.order_id,d.courier_id,p_kind,auth.uid(),pos.latitude,pos.longitude) returning id into i;
 -- A parked/problematic stop is excluded from future route capacity. No status or payment is changed.
 update public.deliveries set capacity_released_at=coalesce(capacity_released_at,now()) where id=d.id;
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(d.store_id,d.order_id,auth.uid(),'delivery_incident_reported',jsonb_build_object('incident',i,'delivery',d.id,'kind',p_kind));
 return i;
end $$;
revoke all on function public.pitacco_report_delivery_incident(uuid,text) from public,anon,authenticated;
grant execute on function public.pitacco_report_delivery_incident(uuid,text) to authenticated;

commit;
