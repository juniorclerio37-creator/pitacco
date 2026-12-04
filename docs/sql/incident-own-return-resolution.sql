-- Apply only after the existing own-return workflow, closure and notification dependencies.
-- The existing cancellation RPC remains the authority for sale, payment and marketplace rules.
begin;
create or replace function public.pitacco_cancel_incident_order(p_incident uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare i public.pitacco_delivery_incidents%rowtype; o public.orders%rowtype; d public.deliveries%rowtype; v_returning boolean;
begin
 if auth.uid() is null or char_length(btrim(coalesce(p_reason,''))) not between 3 and 240 then raise exception 'Informe o motivo do cancelamento';end if;
 select * into i from public.pitacco_delivery_incidents where id=p_incident;
 if not found or not coalesce(public.is_store_manager(i.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into o from public.orders where id=i.order_id and store_id=i.store_id for update;
 if not found or o.source<>'proprio' then raise exception 'Use o cancelamento oficial da origem do pedido';end if;
 select * into d from public.deliveries where id=i.delivery_id and order_id=o.id and store_id=o.store_id for update;
 if not found or d.logistics_provider<>'loja' or d.courier_id is distinct from i.courier_id then raise exception 'Entrega indisponível';end if;
 select * into i from public.pitacco_delivery_incidents where id=p_incident for update;
 if i.state not in ('open','acknowledged') then raise exception 'Ocorrência já encerrada';end if;
 v_returning:=d.collected_at is not null;
 if v_returning and (d.delivery_code_verified_at is not null or not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria')) then raise exception 'Devolução própria indisponível';end if;
 perform public.pitacco_cancel_active_order(o.id,btrim(p_reason));
 if not exists(select 1 from public.orders x where x.id=o.id and x.status='cancelled') or not exists(select 1 from public.deliveries x where x.id=d.id and x.status='cancelada') then raise exception 'Cancelamento não confirmado';end if;
 if v_returning and not exists(select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=d.id and r.store_id=i.store_id and r.courier_id=d.courier_id and r.state='returning') then raise exception 'Devolução não criada; cancelamento revertido';end if;
 if not exists(select 1 from public.pitacco_delivery_incidents x where x.id=i.id and x.state='cancelled') then raise exception 'Ocorrência não encerrada; cancelamento revertido';end if;
 return jsonb_build_object('cancelled',true,'returning',v_returning);
end $f$;
revoke all on function public.pitacco_cancel_incident_order(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_cancel_incident_order(uuid,text) to authenticated;
commit;
