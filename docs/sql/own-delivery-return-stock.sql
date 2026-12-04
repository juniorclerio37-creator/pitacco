-- Staged, after workflow and finance. Finished goods ONLY. Ingredient
-- consumption is irreversible here; the preexisting finished-stock system
-- does not automatically debit sales. Manager must attest an actual prior
-- manual exit and a sealed, identical, lawfully resalable unit.
begin;
create table if not exists pitacco_private.own_return_finished_stock_entries(
 delivery_id uuid not null references pitacco_private.own_delivery_returns(delivery_id) on delete restrict,
 line_no integer not null check(line_no>0),
 store_id uuid not null references public.stores(id),
 product_id uuid not null references public.products(id),
 quantity integer not null check(quantity between 1 and 999),
 actor uuid not null,
 prior_exit_reference text not null check(length(prior_exit_reference) between 5 and 200),
 created_at timestamptz not null default clock_timestamp(),
 primary key(delivery_id,line_no)
);
alter table pitacco_private.own_return_finished_stock_entries enable row level security;
revoke all on pitacco_private.own_return_finished_stock_entries from public,anon,authenticated,service_role;
create or replace function public.pitacco_own_return_restock(p_delivery uuid,p_line integer,p_exit_reference text,p_prior_exit_confirmed boolean,p_sealed_resalable boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;e pitacco_private.own_return_finished_stock_entries%rowtype;
 a uuid:=auth.uid();item jsonb;ins jsonb;pid uuid;qty integer;ref text:=btrim(coalesce(p_exit_reference,''));
begin
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery for update;
 if a is null or not found or not coalesce(public.is_store_manager(r.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if r.state<>'received' or p_line is null or p_line<1 then raise exception 'Conferência física obrigatória' using errcode='55000';end if;
 if p_prior_exit_confirmed is distinct from true or p_sealed_resalable is distinct from true or length(ref) not between 5 and 200 then raise exception 'Confirme saída anterior, identidade e segurança da revenda' using errcode='22023';end if;
 select value into item from jsonb_array_elements(r.items) where value->>'line'=p_line::text;
 select value into ins from jsonb_array_elements(r.inspection) where value->>'line'=p_line::text;
 if item is null or ins is null or coalesce(item->>'finished_product_id','') !~ '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$' or ins->'safety_checked' is distinct from 'true'::jsonb or coalesce(ins->>'eligible','') !~ '^[1-9][0-9]{0,2}$' then raise exception 'Item não elegível para reposição de produto acabado' using errcode='55000';end if;
 pid:=(item->>'finished_product_id')::uuid;qty:=(ins->>'eligible')::integer;
 if qty>(item->>'quantity')::integer then raise exception 'Quantidade inválida' using errcode='22023';end if;
 select * into e from pitacco_private.own_return_finished_stock_entries where delivery_id=p_delivery and line_no=p_line;
 if found then
  if e.product_id<>pid or e.quantity<>qty or e.prior_exit_reference<>ref then raise exception 'Reposição já registrada' using errcode='55000';end if;
  return jsonb_build_object('restocked',true,'quantity',e.quantity);
 end if;
 if exists(select 1 from public.orders o where o.id=r.order_id and o.receipt->>'ifood_test'='true') or exists(select 1 from pitacco_private.ifood_merchants m where m.store_id=r.store_id and m.test_only and not exists(select 1 from pitacco_private.ifood_merchants live where live.store_id=r.store_id and not live.test_only)) then raise exception 'Pedido de teste não altera estoque real' using errcode='55000';end if;
 -- The older sealed-beverage recovery uses its own verified original debit.
 -- Never credit the same product through both recovery systems.
 if exists(select 1 from public.pitacco_cancel_beverage_units u where u.order_id=r.order_id and u.store_id=r.store_id and u.product_id=pid) then raise exception 'Utilize a recuperação de bebidas lacradas vinculada à baixa original' using errcode='55000';end if;
 -- Exact catalog binding and enabled stock only. Do not invent a stock row,
 -- convert ingredients, match product names or re-credit variants/combinations.
 update public.pitacco_finished_product_stock s set balance=s.balance+qty,updated_at=clock_timestamp()
 where s.store_id=r.store_id and s.product_id=pid and s.enabled
 and exists(select 1 from public.products p where p.id=pid and p.store_id=r.store_id);
 if not found then raise exception 'Controle de produto acabado indisponível' using errcode='55000';end if;
 insert into pitacco_private.own_return_finished_stock_entries(delivery_id,line_no,store_id,product_id,quantity,actor,prior_exit_reference) values(p_delivery,p_line,r.store_id,pid,qty,a,ref);
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(r.store_id,r.order_id,a,'own_return_finished_stock_restock',jsonb_build_object('delivery',p_delivery,'line',p_line,'product',pid,'quantity',qty));
 return jsonb_build_object('restocked',true,'quantity',qty);
end $f$;
revoke all on function public.pitacco_own_return_restock(uuid,integer,text,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_restock(uuid,integer,text,boolean,boolean) to authenticated;
create or replace function public.pitacco_own_return_restock_status(p_delivery uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;
begin
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery;
 if auth.uid() is null or not found or not coalesce(public.is_store_manager(r.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if r.state<>'received' then return '[]'::jsonb;end if;
 return coalesce((select jsonb_agg(jsonb_build_object('line', (i->>'line')::integer,'enabled',exists(select 1 from public.pitacco_finished_product_stock s join public.products p on p.id=s.product_id and p.store_id=s.store_id where s.store_id=r.store_id and s.product_id::text=i->>'finished_product_id' and s.enabled and not exists(select 1 from public.pitacco_cancel_beverage_units u where u.order_id=r.order_id and u.store_id=r.store_id and u.product_id=s.product_id)),'restocked',e.quantity is not null,'quantity',e.quantity) order by (i->>'line')::integer)
 from jsonb_array_elements(r.items) i left join pitacco_private.own_return_finished_stock_entries e on e.delivery_id=r.delivery_id and e.line_no=(i->>'line')::integer),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_own_return_restock_status(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_restock_status(uuid) to authenticated;
commit;
