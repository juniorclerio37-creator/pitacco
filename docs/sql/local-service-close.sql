-- Staging: atomic full settlement at base price, only by manager.
begin;
create table pitacco_private.local_service_settlements(
 tab_id uuid primary key,
 store_id uuid not null,
 request_id uuid not null unique,
 method text not null,
 amount numeric(12,2) not null check(amount>0),
 order_count integer not null check(order_count>0),
 confirmed_by uuid not null references auth.users(id),
 confirmed_at timestamptz not null default now(),
 foreign key(store_id,tab_id) references pitacco_private.local_service_tabs(store_id,id) on delete restrict
);
alter table pitacco_private.local_service_settlements enable row level security;
revoke all on pitacco_private.local_service_settlements from public,anon,authenticated,service_role;
create or replace function public.pitacco_local_service_close_options(p_store uuid,p_tab uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $opts$
declare t pitacco_private.local_service_tabs%rowtype; methods jsonb; amount numeric; count_orders integer; blocked boolean;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into t from pitacco_private.local_service_tabs where id=p_tab and store_id=p_store and status='open';
 if not found then raise exception 'Comanda indisponível' using errcode='42501';end if;
 select coalesce(sum(o.gross) filter(where o.status<>'cancelled'),0),count(o.id) filter(where o.status<>'cancelled'),
 coalesce(bool_or(m.order_id is not null or exists(select 1 from public.store_payment_receipts r where r.order_id=o.id) or
 (o.status<>'cancelled' and (o.status<>'accepted' or o.receipt->>'payment' is distinct from 'a_definir' or o.receipt->>'payment_status' is distinct from 'pending' or coalesce(o.receipt->>'payment_confirmed','false')='true' or o.gross<=0))),false)
 into amount,count_orders,blocked from pitacco_private.local_service_tab_orders l join public.orders o on o.id=l.order_id and o.store_id=l.store_id
 left join public.manual_payments m on m.order_id=o.id where l.store_id=p_store and l.tab_id=p_tab;
 select coalesce(jsonb_agg(x),'[]'::jsonb) into methods from jsonb_array_elements(public.pitacco_pos_counter_payment_options(p_store)) x
 where (x->>'adjustment_bps')::integer=0;
 return jsonb_build_object('amount',amount,'order_count',count_orders,'blocked',blocked or count_orders=0,'methods',methods);
end $opts$;
revoke all on function public.pitacco_local_service_close_options(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_close_options(uuid,uuid) to authenticated;

create or replace function public.pitacco_local_service_close(p_store uuid,p_tab uuid,p_request uuid,p_method text,p_expected_cents bigint)
returns jsonb language plpgsql security definer set search_path='' as $close$
declare t pitacco_private.local_service_tabs%rowtype; prior pitacco_private.local_service_settlements%rowtype; opts jsonb; o public.orders%rowtype; actor_id uuid:=auth.uid(); amount_value numeric; n integer:=0;
begin
 if actor_id is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid or p_expected_cents is null or p_expected_cents<=0 or p_method is null then raise exception 'Dados inválidos' using errcode='22023';end if;
 perform 1 from public.stores where id=p_store for update;
 select * into t from pitacco_private.local_service_tabs where id=p_tab and store_id=p_store for update;
 if not found then raise exception 'Comanda indisponível' using errcode='42501';end if;
 select * into prior from pitacco_private.local_service_settlements where tab_id=p_tab and store_id=p_store;
 if found then
  if prior.request_id=p_request and prior.method=p_method and round(prior.amount*100)::bigint=p_expected_cents and prior.confirmed_by=actor_id then return jsonb_build_object('tab_id',p_tab,'status','closed','amount',prior.amount,'method',prior.method,'order_count',prior.order_count);end if;
  raise exception 'Comanda já liquidada' using errcode='55000';
 end if;
 if t.status<>'open' then raise exception 'Comanda não está aberta' using errcode='55000';end if;
 -- Lock original orders before calculating totals to serialize with cancellation.
 perform 1 from public.orders x join pitacco_private.local_service_tab_orders l on l.order_id=x.id and l.store_id=x.store_id where l.store_id=p_store and l.tab_id=p_tab order by x.id for update of x;
 opts:=public.pitacco_local_service_close_options(p_store,p_tab);
 if coalesce((opts->>'blocked')::boolean,true) then raise exception 'Confira os pedidos e recebimentos antes de fechar a comanda' using errcode='55000';end if;
 if not exists(select 1 from jsonb_array_elements(opts->'methods') x where x->>'method'=p_method) then raise exception 'Forma de pagamento indisponível ou exige ajuste de preço' using errcode='22023';end if;
 amount_value:=(opts->>'amount')::numeric;
 if round(amount_value*100)::bigint<>p_expected_cents then raise exception 'Valor final alterado; atualize a comanda' using errcode='22023';end if;
 -- Use existing order IDs and canonical receipt writer, one allocation per
 -- original order. One consolidated settlement is the idempotency record.
 for o in select x.* from public.orders x join pitacco_private.local_service_tab_orders l on l.order_id=x.id and l.store_id=x.store_id where l.store_id=p_store and l.tab_id=p_tab and x.status<>'cancelled' order by x.id loop
  update public.orders set receipt=receipt||jsonb_build_object('payment',p_method,'payment_method',p_method,'payment_channel','presencial','local_service_settlement',p_request) where id=o.id and store_id=p_store;
  perform public.confirm_manual_payment(o.id,o.request_id,o.gross,'Recebimento integral da comanda');
  update public.orders set receipt=receipt||jsonb_build_object('payment_status','paid','payment_confirmed',true,'local_service_closed',true) where id=o.id and store_id=p_store;
  n:=n+1;
 end loop;
 insert into pitacco_private.local_service_settlements(tab_id,store_id,request_id,method,amount,order_count,confirmed_by) values(p_tab,p_store,p_request,p_method,amount_value,n,actor_id);
 update pitacco_private.local_service_tabs set status='closed',ended_at=now(),ended_by=actor_id where id=p_tab and store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor_id,'local_service_tab_closed',jsonb_build_object('tab_id',p_tab,'request_id',p_request,'method',p_method,'amount',amount_value,'order_count',n));
 return jsonb_build_object('tab_id',p_tab,'status','closed','amount',amount_value,'method',p_method,'order_count',n);
end $close$;
revoke all on function public.pitacco_local_service_close(uuid,uuid,uuid,text,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_close(uuid,uuid,uuid,text,bigint) to authenticated;
notify pgrst,'reload schema';
commit;
