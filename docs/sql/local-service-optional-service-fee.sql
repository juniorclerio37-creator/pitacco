-- Staging: optional 10% service fee, only at cashier settlement.
begin;
alter table pitacco_private.local_service_settings add column service_fee_enabled boolean not null default false;
alter table pitacco_private.local_service_settlements add column service_amount numeric(12,2) not null default 0 check(service_amount>=0 and service_amount<=amount),add column service_included boolean not null default false;
create or replace function public.pitacco_local_service_config(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $config$
declare cfg pitacco_private.local_service_settings%rowtype; rows jsonb;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into cfg from pitacco_private.local_service_settings where store_id=p_store;
 select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'label',t.label,'active',t.active,'revision',t.revision,'occupied',exists(select 1 from pitacco_private.local_service_tabs c where c.store_id=p_store and c.table_id=t.id and c.status='open')) order by t.label,t.id),'[]'::jsonb) into rows from pitacco_private.local_service_tables t where t.store_id=p_store;
 return jsonb_build_object('enabled',coalesce(cfg.enabled,false),'allow_standalone',coalesce(cfg.allow_standalone,false),'revision',coalesce(cfg.revision,0),'tables',rows,'service_fee_enabled',coalesce(cfg.service_fee_enabled,false));
end $config$;
revoke all on function public.pitacco_local_service_config(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_config(uuid) to authenticated;

create or replace function public.pitacco_save_local_service_config(p_store uuid,p_enabled boolean,p_allow_standalone boolean,p_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $save$
declare cfg pitacco_private.local_service_settings%rowtype;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_enabled is null or p_allow_standalone is null or p_revision is null then raise exception 'Configuração inválida' using errcode='22023';end if;
 -- All config/table/open operations acquire this same store lock first.
 perform 1 from public.stores where id=p_store for update;
 insert into pitacco_private.local_service_settings(store_id) values(p_store) on conflict do nothing;
 select * into strict cfg from pitacco_private.local_service_settings where store_id=p_store for update;
 if cfg.revision<>p_revision then raise exception 'Configuração alterada. Atualize a tela.' using errcode='40001';end if;
 if exists(select 1 from pitacco_private.local_service_tabs c where c.store_id=p_store and c.status='open' and (not p_enabled or (c.table_id is null and not p_allow_standalone))) then raise exception 'Encerre as comandas abertas antes de desativar.' using errcode='55000';end if;
 update pitacco_private.local_service_settings set enabled=p_enabled,allow_standalone=p_allow_standalone,revision=revision+1,updated_at=now() where store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,auth.uid(),'local_service_config_saved',jsonb_build_object('enabled',p_enabled,'allow_standalone',p_allow_standalone,'revision',cfg.revision+1));
 return public.pitacco_local_service_config(p_store);
end $save$;
revoke all on function public.pitacco_save_local_service_config(uuid,boolean,boolean,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_save_local_service_config(uuid,boolean,boolean,bigint) to authenticated;


create or replace function public.pitacco_save_local_service_with_service(p_store uuid,p_enabled boolean,p_allow_standalone boolean,p_revision bigint,p_service_fee_enabled boolean)
returns jsonb language plpgsql security definer set search_path='' as $save$
begin
 if p_service_fee_enabled is null then raise exception 'Configuração inválida' using errcode='22023';end if;
 -- Canonical writer checks manager, store lock, revision and open tabs.
 perform public.pitacco_save_local_service_config(p_store,p_enabled,p_allow_standalone,p_revision);
 update pitacco_private.local_service_settings set service_fee_enabled=p_service_fee_enabled where store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,auth.uid(),'local_service_fee_configured',jsonb_build_object('enabled',p_service_fee_enabled));
 return public.pitacco_local_service_config(p_store);
end $save$;
revoke all on function public.pitacco_save_local_service_with_service(uuid,boolean,boolean,bigint,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_save_local_service_with_service(uuid,boolean,boolean,bigint,boolean) to authenticated;

create or replace function public.pitacco_local_service_service_options(p_store uuid,p_tab uuid,p_include_service boolean)
returns jsonb language plpgsql stable security definer set search_path='' as $opts$
declare original jsonb; cfg pitacco_private.local_service_settings%rowtype; fee_cents bigint; methods jsonb;
begin
 if p_include_service is null then raise exception 'Configuração inválida' using errcode='22023';end if;
 original:=public.pitacco_local_service_priced_options(p_store,p_tab);
 select * into cfg from pitacco_private.local_service_settings where store_id=p_store;
 if p_include_service and not coalesce(cfg.service_fee_enabled,false) then raise exception 'Taxa de serviço desabilitada' using errcode='22023';end if;
 fee_cents:=case when p_include_service then round((original->>'amount')::numeric*10)::bigint else 0 end;
 select coalesce(jsonb_agg(x||jsonb_build_object('total_cents',(x->>'total_cents')::bigint+fee_cents) order by ord),'[]'::jsonb)
 into methods from jsonb_array_elements(original->'methods') with ordinality m(x,ord)
 where (x->>'total_cents')::bigint+fee_cents<=999999999999;
 return original||jsonb_build_object('methods',methods,'service_enabled',coalesce(cfg.service_fee_enabled,false),'service_included',p_include_service,'service_cents',fee_cents,
 'fingerprint',encode(sha256(convert_to(jsonb_build_array(original->>'fingerprint',coalesce(cfg.revision,0),p_include_service,fee_cents)::text,'UTF8')),'hex'));
end $opts$;
revoke all on function public.pitacco_local_service_service_options(uuid,uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_service_options(uuid,uuid,boolean) to authenticated;
create or replace function public.pitacco_local_service_close_with_service(p_store uuid,p_tab uuid,p_request uuid,p_method text,p_expected_cents bigint,p_revision bigint,p_fingerprint text,p_include_service boolean)
returns jsonb language plpgsql security definer set search_path='' as $close$
declare t pitacco_private.local_service_tabs%rowtype; prior pitacco_private.local_service_settlements%rowtype; opts jsonb; rule jsonb; breakdown jsonb; o public.orders%rowtype; actor_id uuid:=auth.uid(); amount_value numeric; base_value numeric; new_amount numeric; n integer:=0; allocation numeric:=0; service_total bigint:=0; running_base bigint:=0; allocated_service bigint:=0; order_service bigint;
begin
 if actor_id is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_include_service is null or p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid or p_expected_cents is null or p_expected_cents<=0 or p_revision is null or p_revision<0 or p_method is null or coalesce(p_fingerprint,'') !~ '^[0-9a-f]{64}$' then raise exception 'Dados inválidos' using errcode='22023';end if;
 perform 1 from public.stores where id=p_store for update;
 select * into t from pitacco_private.local_service_tabs where id=p_tab and store_id=p_store for update;
 if not found then raise exception 'Comanda indisponível' using errcode='42501';end if;
 select * into prior from pitacco_private.local_service_settlements where tab_id=p_tab and store_id=p_store;
 if found then
  if prior.request_id=p_request and prior.method=p_method and round(prior.amount*100)::bigint=p_expected_cents and prior.confirmed_by=actor_id and prior.price_revision=p_revision and prior.order_fingerprint=p_fingerprint and prior.service_included=p_include_service then
   return jsonb_build_object('tab_id',p_tab,'status','closed','amount',prior.amount,'base_amount',prior.base_amount,'service_amount',prior.service_amount,'method',prior.method,'order_count',prior.order_count);end if;
  raise exception 'Comanda já liquidada' using errcode='55000';
 end if;
 if t.status<>'open' then raise exception 'Comanda não está aberta' using errcode='55000';end if;
 -- Lock the same payment-rule key as the existing publication RPC and the
 -- configuration row so changes cannot race with the final price snapshot.
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_store::text||':balcao:'||p_method,0));
 perform 1 from public.public_menu_settings where store_id=p_store for share;
 perform 1 from public.orders x join pitacco_private.local_service_tab_orders l on l.order_id=x.id and l.store_id=x.store_id where l.store_id=p_store and l.tab_id=p_tab order by x.id for update of x;
 opts:=public.pitacco_local_service_service_options(p_store,p_tab,p_include_service);
 if coalesce((opts->>'blocked')::boolean,true) then raise exception 'Confira os pedidos e recebimentos antes de fechar a comanda' using errcode='55000';end if;
 select value into rule from jsonb_array_elements(opts->'methods') where value->>'method'=p_method;
 if rule is null or (rule->>'revision')::bigint is distinct from p_revision or (rule->>'total_cents')::bigint is distinct from p_expected_cents or opts->>'fingerprint' is distinct from p_fingerprint then
  raise exception 'Valor final alterado; atualize a comanda' using errcode='22023';end if;
 amount_value:=p_expected_cents::numeric/100;base_value:=(opts->>'amount')::numeric;service_total:=(opts->>'service_cents')::bigint;
 for o in select x.* from public.orders x join pitacco_private.local_service_tab_orders l on l.order_id=x.id and l.store_id=x.store_id where l.store_id=p_store and l.tab_id=p_tab and x.status<>'cancelled' order by x.id loop
  breakdown:=pitacco_private.payment_price_breakdown(round(o.gross*100)::bigint,0,0,p_method,(rule->>'adjustment_bps')::integer,0)||jsonb_build_object('revision',p_revision,'channel','balcao','method',p_method);
  running_base:=running_base+round(o.gross*100)::bigint;
  order_service:=case when p_include_service then round(running_base::numeric/10)::bigint-allocated_service else 0 end;
  allocated_service:=allocated_service+order_service;
  new_amount:=((breakdown->>'total_cents')::bigint+order_service)::numeric/100;
  -- No new sale, order, stock decrement, commission entry or print request.
  -- Use the same gross + payment_price receipt fields as regular POS.
  update public.orders set gross=new_amount,receipt=receipt||jsonb_build_object('total',new_amount,'service_fee',order_service::numeric/100,'payment_price',case when (rule->>'adjustment_bps')::integer<>0 then breakdown else null end,'payment',p_method,'payment_method',p_method,'payment_channel','presencial','local_service_settlement',p_request,'local_service_base_total',o.gross) where id=o.id and store_id=p_store;
  perform public.confirm_manual_payment(o.id,o.request_id,new_amount,'Recebimento integral da comanda');
  update public.orders set receipt=receipt||jsonb_build_object('payment_status','paid','payment_confirmed',true,'local_service_closed',true) where id=o.id and store_id=p_store;
  allocation:=allocation+new_amount;n:=n+1;
 end loop;
 if allocation<>amount_value or allocated_service<>service_total then raise exception 'Total de recebimentos divergente' using errcode='55000';end if;
 insert into pitacco_private.local_service_settlements(tab_id,store_id,request_id,method,amount,order_count,confirmed_by,base_amount,price_revision,order_fingerprint,service_amount,service_included) values(p_tab,p_store,p_request,p_method,amount_value,n,actor_id,base_value,p_revision,p_fingerprint,service_total::numeric/100,p_include_service);
 update pitacco_private.local_service_tabs set status='closed',ended_at=now(),ended_by=actor_id where id=p_tab and store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor_id,'local_service_tab_closed',jsonb_build_object('tab_id',p_tab,'request_id',p_request,'method',p_method,'base_amount',base_value,'service_amount',service_total::numeric/100,'amount',amount_value,'price_revision',p_revision,'order_count',n));
 return jsonb_build_object('tab_id',p_tab,'status','closed','amount',amount_value,'base_amount',base_value,'service_amount',service_total::numeric/100,'method',p_method,'order_count',n);
end $close$;

revoke all on function public.pitacco_local_service_close_with_service(uuid,uuid,uuid,text,bigint,bigint,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_close_with_service(uuid,uuid,uuid,text,bigint,bigint,text,boolean) to authenticated;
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
 'amount',s.amount,'base_amount',coalesce(s.base_amount,s.amount),'service_amount',s.service_amount,'adjustment',s.amount-coalesce(s.base_amount,s.amount)-s.service_amount,'method',s.method,'order_count',s.order_count,'confirmed_at',s.confirmed_at,'price_revision',s.price_revision) end);
end $detail$;
revoke all on function public.pitacco_local_service_history_detail(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_history_detail(uuid,uuid,integer) to authenticated;

notify pgrst,'reload schema';
commit;
