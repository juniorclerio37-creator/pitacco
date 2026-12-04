-- Staged after workflow and stock. Reuse the existing loss/stock ledger.
-- Do not issue a second finished-stock credit for the same sealed beverage.
begin;
create or replace function pitacco_private.own_return_beverage_limit(p_store uuid,p_order uuid,p_product uuid)
returns integer language sql stable set search_path='' as $f$
 select case when count(distinct r.delivery_id)<>1 or bool_or(r.state<>'received') then 0
 else coalesce(sum(case when r.state='received' and i->>'finished_product_id'=p_product::text
  and x->'safety_checked'='true'::jsonb and x->>'eligible' ~ '^[1-9][0-9]{0,2}$'
  then least((i->>'quantity')::integer,(x->>'eligible')::integer) else 0 end),0)::integer end
 from pitacco_private.own_delivery_returns r
 left join lateral jsonb_array_elements(r.items) i on true
 left join lateral jsonb_array_elements(coalesce(r.inspection,'[]'::jsonb)) x on x->>'line'=i->>'line'
 where r.store_id=p_store and r.order_id=p_order
$f$;
revoke all on function pitacco_private.own_return_beverage_limit(uuid,uuid,uuid) from public,anon,authenticated,service_role;
-- Apply the same physical quantity cap to the old Financeiro button as
-- to the new return dialog. Original idempotent replay occurs before this gate.
do $patch$
declare f text;anchor text:='if already_qty+p_quantity>u.ordered_quantity then';
begin
 select pg_get_functiondef('public.pitacco_confirm_sealed_beverage_return(uuid,uuid,uuid,integer,uuid,boolean,boolean)'::regprocedure) into f;
 if strpos(f,'pitacco_private.own_return_beverage_limit(')>0 then return;end if;
 if strpos(f,anchor)=0 then raise exception 'Unexpected sealed beverage recovery definition';end if;
 execute replace(f,anchor,$gate$
 if exists(select 1 from pitacco_private.own_delivery_returns r where r.store_id=p_store and r.order_id=p_order) then
  if already_qty+p_quantity>pitacco_private.own_return_beverage_limit(p_store,p_order,p_product) then
   raise exception 'Quantidade superior à conferência física da devolução' using errcode='22023';
  end if;
 end if;
 if already_qty+p_quantity>u.ordered_quantity then
 $gate$);
end $patch$;
create or replace function public.pitacco_own_return_beverages(p_delivery uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;
begin
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery;
 if auth.uid() is null or not found or not coalesce(public.is_store_manager(r.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if r.state<>'received' then return '[]'::jsonb;end if;
 return coalesce((select jsonb_agg(jsonb_build_object('product_id',u.product_id,'name',u.product_name,
 'confirmed',least(u.ordered_quantity,pitacco_private.own_return_beverage_limit(r.store_id,r.order_id,u.product_id)),
 'recovered',coalesce(t.qty,0),
 'available',greatest(0,least(u.ordered_quantity,pitacco_private.own_return_beverage_limit(r.store_id,r.order_id,u.product_id))-coalesce(t.qty,0))) order by u.product_name,u.product_id)
 from public.pitacco_cancel_beverage_units u
 join public.orders o on o.id=u.order_id and o.store_id=u.store_id and o.source='proprio' and o.status in ('cancelled','rejected')
 left join lateral(select sum(v.returned_quantity)::integer qty from public.pitacco_cancel_beverage_returns v where v.store_id=u.store_id and v.order_id=u.order_id and v.product_id=u.product_id)t on true
 where u.store_id=r.store_id and u.order_id=r.order_id),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_own_return_beverages(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_beverages(uuid) to authenticated;
create or replace function public.pitacco_own_return_recover_beverage(p_delivery uuid,p_product uuid,p_quantity integer,p_sealed_intact boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;u public.pitacco_cancel_beverage_units%rowtype;already_qty integer;remaining integer;j jsonb;
begin
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery;
 if auth.uid() is null or not found or not coalesce(public.is_store_manager(r.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if r.state<>'received' or p_sealed_intact is distinct from true or p_quantity is null or p_quantity not between 1 and 20 then raise exception 'Confirme recebimento, lacre, conservação e quantidade' using errcode='22023';end if;
 -- Same order lock as the existing recovery function, preserving its checks.
 perform 1 from public.orders o where o.id=r.order_id and o.store_id=r.store_id and o.source='proprio' and o.status in ('cancelled','rejected') for update;
 if not found then raise exception 'Pedido próprio ainda não cancelado';end if;
 select * into u from public.pitacco_cancel_beverage_units where order_id=r.order_id and store_id=r.store_id and product_id=p_product;
 if not found then raise exception 'Sem baixa original de bebida lacrada';end if;
 select coalesce(sum(v.returned_quantity),0)::integer into already_qty from public.pitacco_cancel_beverage_returns v where v.order_id=r.order_id and v.store_id=r.store_id and v.product_id=p_product;
 remaining:=greatest(0,least(u.ordered_quantity,pitacco_private.own_return_beverage_limit(r.store_id,r.order_id,p_product))-already_qty);
 -- An entire available quantity is recovered at once. A stale click or retry
 -- can never credit additional units. Do not silently change the requested amount.
 if remaining=0 then return jsonb_build_object('recovered',false,'reason','nothing_available');end if;
 if p_quantity<>remaining then raise exception 'Quantidade mudou. Atualize a conferência.' using errcode='55000';end if;
 j:=public.pitacco_confirm_sealed_beverage_return(r.store_id,r.order_id,p_product,remaining,gen_random_uuid(),true,true);
 return j||jsonb_build_object('recovered',true);
end $f$;
revoke all on function public.pitacco_own_return_recover_beverage(uuid,uuid,integer,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_recover_beverage(uuid,uuid,integer,boolean) to authenticated;
commit;
