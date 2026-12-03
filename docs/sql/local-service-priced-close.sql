-- Staging: price-aware tab close. Use canonical per-order rounding so original
-- receipt totals, settlement allocations and financial reports reconcile.
begin;
alter table pitacco_private.local_service_settlements add column base_amount numeric(12,2),add column price_revision bigint not null default 0,add column order_fingerprint text;
create or replace function public.pitacco_local_service_priced_options(p_store uuid,p_tab uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $opts$
declare initial jsonb; rule jsonb; o record; breakdown jsonb; total_cents bigint; base_cents bigint; rate integer; rev bigint; choices jsonb:='[]'::jsonb; valid boolean; fingerprint text;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 initial:=public.pitacco_local_service_close_options(p_store,p_tab);
 select encode(sha256(convert_to(coalesce(jsonb_agg(jsonb_build_array(x.id,x.gross,x.status,x.receipt->>'payment_status') order by x.id),'[]'::jsonb)::text,'UTF8')),'hex')
 into fingerprint from public.orders x join pitacco_private.local_service_tab_orders l on l.order_id=x.id and l.store_id=x.store_id where l.store_id=p_store and l.tab_id=p_tab;
 if coalesce((initial->>'blocked')::boolean,true) then return initial||jsonb_build_object('methods','[]'::jsonb,'fingerprint',fingerprint);end if;
 base_cents:=round((initial->>'amount')::numeric*100)::bigint;
 for rule in select value from jsonb_array_elements(public.pitacco_pos_counter_payment_options(p_store)) loop
  rate:=(rule->>'adjustment_bps')::integer;rev:=(rule->>'revision')::bigint;total_cents:=0;valid:=true;
  for o in select x.gross,x.receipt from public.orders x join pitacco_private.local_service_tab_orders l on l.order_id=x.id and l.store_id=x.store_id where l.store_id=p_store and l.tab_id=p_tab and x.status<>'cancelled' order by x.id loop
   -- Local launches have no delivery fee or discount. Do not silently reprice
   -- a modified or inconsistent order.
   if coalesce((o.receipt->>'delivery_fee')::numeric,0)<>0 or coalesce((o.receipt->>'discount')::numeric,0)<>0 or round((o.receipt->>'subtotal')::numeric*100)::bigint is distinct from round(o.gross*100)::bigint then valid:=false;exit;end if;
   if round(o.gross*100)::bigint+round(round(o.gross*100)*rate/10000)::bigint not between 1 and 1000000 then valid:=false;exit;end if;
   breakdown:=pitacco_private.payment_price_breakdown(round(o.gross*100)::bigint,0,0,rule->>'method',rate,0);
   total_cents:=total_cents+(breakdown->>'total_cents')::bigint;
  end loop;
  if valid and total_cents between 1 and 999999999999 then
   choices:=choices||jsonb_build_array(rule||jsonb_build_object('total_cents',total_cents,'adjustment_cents',total_cents-base_cents));
  end if;
 end loop;
 return initial||jsonb_build_object('methods',choices,'fingerprint',fingerprint);
end $opts$;
revoke all on function public.pitacco_local_service_priced_options(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_priced_options(uuid,uuid) to authenticated;

create or replace function public.pitacco_local_service_close_priced(p_store uuid,p_tab uuid,p_request uuid,p_method text,p_expected_cents bigint,p_revision bigint,p_fingerprint text)
returns jsonb language plpgsql security definer set search_path='' as $close$
declare t pitacco_private.local_service_tabs%rowtype; prior pitacco_private.local_service_settlements%rowtype; opts jsonb; rule jsonb; breakdown jsonb; o public.orders%rowtype; actor_id uuid:=auth.uid(); amount_value numeric; base_value numeric; new_amount numeric; n integer:=0; allocation numeric:=0;
begin
 if actor_id is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid or p_expected_cents is null or p_expected_cents<=0 or p_revision is null or p_revision<0 or p_method is null or coalesce(p_fingerprint,'') !~ '^[0-9a-f]{64}$' then raise exception 'Dados inválidos' using errcode='22023';end if;
 perform 1 from public.stores where id=p_store for update;
 select * into t from pitacco_private.local_service_tabs where id=p_tab and store_id=p_store for update;
 if not found then raise exception 'Comanda indisponível' using errcode='42501';end if;
 select * into prior from pitacco_private.local_service_settlements where tab_id=p_tab and store_id=p_store;
 if found then
  if prior.request_id=p_request and prior.method=p_method and round(prior.amount*100)::bigint=p_expected_cents and prior.confirmed_by=actor_id and prior.price_revision=p_revision and prior.order_fingerprint=p_fingerprint then
   return jsonb_build_object('tab_id',p_tab,'status','closed','amount',prior.amount,'base_amount',prior.base_amount,'method',prior.method,'order_count',prior.order_count);end if;
  raise exception 'Comanda já liquidada' using errcode='55000';
 end if;
 if t.status<>'open' then raise exception 'Comanda não está aberta' using errcode='55000';end if;
 -- Lock the same payment-rule key as the existing publication RPC and the
 -- configuration row so changes cannot race with the final price snapshot.
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text||':balcao:'||p_method,0));
 perform 1 from public.public_menu_settings where store_id=p_store for share;
 perform 1 from public.orders x join pitacco_private.local_service_tab_orders l on l.order_id=x.id and l.store_id=x.store_id where l.store_id=p_store and l.tab_id=p_tab order by x.id for update of x;
 opts:=public.pitacco_local_service_priced_options(p_store,p_tab);
 if coalesce((opts->>'blocked')::boolean,true) then raise exception 'Confira os pedidos e recebimentos antes de fechar a comanda' using errcode='55000';end if;
 select value into rule from jsonb_array_elements(opts->'methods') where value->>'method'=p_method;
 if rule is null or (rule->>'revision')::bigint is distinct from p_revision or (rule->>'total_cents')::bigint is distinct from p_expected_cents or opts->>'fingerprint' is distinct from p_fingerprint then
  raise exception 'Valor final alterado; atualize a comanda' using errcode='22023';end if;
 amount_value:=p_expected_cents::numeric/100;base_value:=(opts->>'amount')::numeric;
 for o in select x.* from public.orders x join pitacco_private.local_service_tab_orders l on l.order_id=x.id and l.store_id=x.store_id where l.store_id=p_store and l.tab_id=p_tab and x.status<>'cancelled' order by x.id loop
  breakdown:=pitacco_private.payment_price_breakdown(round(o.gross*100)::bigint,0,0,p_method,(rule->>'adjustment_bps')::integer,0)||jsonb_build_object('revision',p_revision,'channel','balcao','method',p_method);
  new_amount:=(breakdown->>'total_cents')::numeric/100;
  -- No new sale, order, stock decrement, commission entry or print request.
  -- Use the same gross + payment_price receipt fields as regular POS.
  update public.orders set gross=new_amount,receipt=receipt||jsonb_build_object('total',new_amount,'payment_price',case when (rule->>'adjustment_bps')::integer<>0 then breakdown else null end,'payment',p_method,'payment_method',p_method,'payment_channel','presencial','local_service_settlement',p_request,'local_service_base_total',o.gross) where id=o.id and store_id=p_store;
  perform public.confirm_manual_payment(o.id,o.request_id,new_amount,'Recebimento integral da comanda');
  update public.orders set receipt=receipt||jsonb_build_object('payment_status','paid','payment_confirmed',true,'local_service_closed',true) where id=o.id and store_id=p_store;
  allocation:=allocation+new_amount;n:=n+1;
 end loop;
 if allocation<>amount_value then raise exception 'Total de recebimentos divergente' using errcode='55000';end if;
 insert into pitacco_private.local_service_settlements(tab_id,store_id,request_id,method,amount,order_count,confirmed_by,base_amount,price_revision,order_fingerprint) values(p_tab,p_store,p_request,p_method,amount_value,n,actor_id,base_value,p_revision,p_fingerprint);
 update pitacco_private.local_service_tabs set status='closed',ended_at=now(),ended_by=actor_id where id=p_tab and store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor_id,'local_service_tab_closed',jsonb_build_object('tab_id',p_tab,'request_id',p_request,'method',p_method,'base_amount',base_value,'amount',amount_value,'price_revision',p_revision,'order_count',n));
 return jsonb_build_object('tab_id',p_tab,'status','closed','amount',amount_value,'base_amount',base_value,'method',p_method,'order_count',n);
end $close$;
revoke all on function public.pitacco_local_service_close_priced(uuid,uuid,uuid,text,bigint,bigint,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_close_priced(uuid,uuid,uuid,text,bigint,bigint,text) to authenticated;
notify pgrst,'reload schema';
commit;
