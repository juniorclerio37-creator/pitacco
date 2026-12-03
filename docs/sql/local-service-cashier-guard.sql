-- Staging: restrict every receipt insertion for a linked order to cashier settlement.
begin;
create table pitacco_private.local_service_receipt_authorizations(
 order_id uuid primary key references pitacco_private.local_service_tab_orders(order_id),
 store_id uuid not null,
 tab_id uuid not null,
 settlement_request uuid not null,
 actor_id uuid not null,
 amount numeric(12,2) not null check(amount>0),
 foreign key(store_id,tab_id) references pitacco_private.local_service_tabs(store_id,id)
);
alter table pitacco_private.local_service_receipt_authorizations enable row level security;
revoke all on pitacco_private.local_service_receipt_authorizations from public,anon,authenticated,service_role;
create or replace function pitacco_private.guard_local_service_receipt()
returns trigger language plpgsql security definer set search_path='' as $guard$
begin
 if not exists(select 1 from pitacco_private.local_service_tab_orders l where l.order_id=new.order_id) then return new;end if;
 if not exists(
 select 1 from pitacco_private.local_service_receipt_authorizations a
 join pitacco_private.local_service_tab_orders l on l.order_id=a.order_id and l.store_id=a.store_id and l.tab_id=a.tab_id
 join pitacco_private.local_service_tabs t on t.id=l.tab_id and t.store_id=l.store_id and t.status='open'
 join public.orders o on o.id=l.order_id and o.store_id=l.store_id
 where a.order_id=new.order_id and a.store_id=new.store_id and a.actor_id=auth.uid()
 and public.is_store_manager(a.store_id) and a.amount=o.gross and a.amount=new.amount
 and o.receipt->>'local_service_settlement'=a.settlement_request::text
 ) then raise exception 'Receba a mesa ou comanda exclusivamente pelo fechamento no caixa' using errcode='42501';end if;
 return new;
end $guard$;
revoke all on function pitacco_private.guard_local_service_receipt() from public,anon,authenticated,service_role;
create trigger local_service_manual_receipt_guard before insert on public.manual_payments for each row execute function pitacco_private.guard_local_service_receipt();
create trigger local_service_ledger_receipt_guard before insert on public.store_payment_receipts for each row execute function pitacco_private.guard_local_service_receipt();

-- Protect existing financial records as well as new insertions. A receipt
-- cannot be moved into or out of a local-service order by changing its key.
-- No receipt correction or deletion is permitted until a dedicated, audited
-- reversal transaction is implemented. Non-local sales keep their own rules.
create or replace function pitacco_private.guard_local_service_receipt_mutation()
returns trigger language plpgsql security definer set search_path='' as $mutation$
begin
 if exists(select 1 from pitacco_private.local_service_tab_orders l where l.order_id=old.order_id) then
  raise exception 'Recebimento de comanda exige estorno específico' using errcode='42501';
 end if;
 if tg_op='UPDATE' then
  if exists(select 1 from pitacco_private.local_service_tab_orders l where l.order_id=new.order_id) then
   raise exception 'Recebimento não pode ser transferido para uma comanda' using errcode='42501';
  end if;
  return new;
 end if;
 return old;
end $mutation$;
revoke all on function pitacco_private.guard_local_service_receipt_mutation() from public,anon,authenticated,service_role;
create trigger local_service_manual_receipt_mutation_guard before update or delete on public.manual_payments for each row execute function pitacco_private.guard_local_service_receipt_mutation();
create trigger local_service_ledger_receipt_mutation_guard before update or delete on public.store_payment_receipts for each row execute function pitacco_private.guard_local_service_receipt_mutation();

-- A settled order must not be cancelled using the ordinary unpaid-order flow.
-- A future refund/reversal procedure must explicitly reconcile the account.
create or replace function pitacco_private.guard_local_service_paid_cancel()
returns trigger language plpgsql security definer set search_path='' as $guard$
begin
 if new.status='cancelled' and old.status is distinct from new.status and exists(
 select 1 from pitacco_private.local_service_tab_orders l join pitacco_private.local_service_settlements s on s.tab_id=l.tab_id and s.store_id=l.store_id
 where l.order_id=old.id and l.store_id=old.store_id)
 then raise exception 'Comanda já recebida. Cancelamento exige estorno específico.' using errcode='42501';end if;
 return new;
end $guard$;
revoke all on function pitacco_private.guard_local_service_paid_cancel() from public,anon,authenticated,service_role;
create trigger local_service_paid_cancel_guard before update of status on public.orders for each row execute function pitacco_private.guard_local_service_paid_cancel();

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
  insert into pitacco_private.local_service_receipt_authorizations(order_id,store_id,tab_id,settlement_request,actor_id,amount)
  values(o.id,p_store,p_tab,p_request,actor_id,new_amount);
  perform public.confirm_manual_payment(o.id,o.request_id,new_amount,'Recebimento integral da comanda');
  -- confirm_manual_payment writes manual_payments only; the payment ledger
  -- is a separate physical receipt record. Keep both in this transaction.
  -- Use the original order request, unique within this store; any collision
  -- or previous payment aborts the entire settlement rather than duplicating it.
  if exists(select 1 from public.store_payment_receipts where order_id=o.id) then
   raise exception 'Pedido já possui recebimento financeiro' using errcode='55000';
  end if;
  insert into public.store_payment_receipts(store_id,order_id,amount,method,reference,recorded_by,request_id)
  values(p_store,o.id,new_amount,case when p_method in ('dinheiro','cartao_credito','cartao_debito') then p_method when p_method in ('pix','pix_manual','pix_maquininha') then 'pix' else 'outro' end,
   'Recebimento integral da comanda',actor_id,o.request_id);
  delete from pitacco_private.local_service_receipt_authorizations where order_id=o.id;
  update public.orders set receipt=receipt||jsonb_build_object('payment_status','paid','payment_confirmed',true,'local_service_closed',true) where id=o.id and store_id=p_store;
  allocation:=allocation+new_amount;n:=n+1;
 end loop;
 if allocation<>amount_value or allocated_service<>service_total then raise exception 'Total de recebimentos divergente' using errcode='55000';end if;
 insert into pitacco_private.local_service_settlements(tab_id,store_id,request_id,method,amount,order_count,confirmed_by,base_amount,price_revision,order_fingerprint,service_amount,service_included) values(p_tab,p_store,p_request,p_method,amount_value,n,actor_id,base_value,p_revision,p_fingerprint,service_total::numeric/100,p_include_service);
 update pitacco_private.local_service_tabs set status='closed',ended_at=now(),ended_by=actor_id where id=p_tab and store_id=p_store;
 insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor_id,'local_service_tab_closed',jsonb_build_object('tab_id',p_tab,'request_id',p_request,'method',p_method,'base_amount',base_value,'service_amount',service_total::numeric/100,'amount',amount_value,'price_revision',p_revision,'order_count',n));
 return jsonb_build_object('tab_id',p_tab,'status','closed','amount',amount_value,'base_amount',base_value,'service_amount',service_total::numeric/100,'method',p_method,'order_count',n);
end $close$;


-- Only the latest closing RPC can authorize receipts. Older staging writers
-- cannot be called by clients to bypass the price/fee confirmation snapshot.
revoke all on function public.pitacco_local_service_close(uuid,uuid,uuid,text,bigint),
 public.pitacco_local_service_close_priced(uuid,uuid,uuid,text,bigint,bigint,text) from public,anon,authenticated,service_role;
-- Staging: record a completed EXTERNAL full refund; never initiate a transfer.
-- The original receipts, consumption, stock and settlement remain immutable.
create table pitacco_private.local_service_refunds(
 tab_id uuid primary key references pitacco_private.local_service_settlements(tab_id) on delete restrict,
 store_id uuid not null,
 request_id uuid not null unique,
 amount numeric(12,2) not null check(amount>0),
 method text not null,
 reason text not null check(char_length(reason) between 3 and 500),
 external_reference text not null check(char_length(external_reference) between 1 and 160),
 confirmed_by uuid not null references auth.users(id),
 confirmed_at timestamptz not null default now(),
 foreign key(store_id,tab_id) references pitacco_private.local_service_tabs(store_id,id) on delete restrict
);
alter table pitacco_private.local_service_refunds enable row level security;
revoke all on pitacco_private.local_service_refunds from public,anon,authenticated,service_role;
create index local_service_refund_period on pitacco_private.local_service_refunds(store_id,confirmed_at);
create or replace function public.pitacco_local_service_record_refund(p_store uuid,p_tab uuid,p_request uuid,p_expected_cents bigint,p_reason text,p_reference text,p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path='' as $refund$
declare s pitacco_private.local_service_settlements%rowtype; r pitacco_private.local_service_refunds%rowtype; actor_id uuid:=auth.uid(); reason_value text:=btrim(coalesce(p_reason,'')); reference_value text:=coalesce(nullif(btrim(coalesce(p_reference,'')),''),'Registro interno '||p_request::text); manual_total numeric; ledger_total numeric; manual_count bigint; ledger_count bigint;
begin
 if actor_id is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_confirmed is distinct from true or p_request is null or p_request='00000000-0000-0000-0000-000000000000'::uuid or p_expected_cents is null or p_expected_cents<=0 or char_length(reason_value) not between 3 and 500 or char_length(reference_value) not between 1 and 160 then
  raise exception 'Confirme a devolução integral já realizada e informe o motivo' using errcode='22023';end if;
 perform 1 from public.stores where id=p_store for update;
 perform 1 from pitacco_private.local_service_tabs where store_id=p_store and id=p_tab and status='closed' for update;
 if not found then raise exception 'Comanda liquidada indisponível' using errcode='42501';end if;
 select * into s from pitacco_private.local_service_settlements where store_id=p_store and tab_id=p_tab for update;
 if not found then raise exception 'Recebimento indisponível' using errcode='55000';end if;
 if round(s.amount*100)::bigint<>p_expected_cents then raise exception 'Valor de devolução divergente' using errcode='22023';end if;
 select * into r from pitacco_private.local_service_refunds where store_id=p_store and tab_id=p_tab;
 if found then
  if r.request_id is distinct from p_request or r.confirmed_by is distinct from actor_id or r.reason is distinct from reason_value or r.external_reference is distinct from reference_value then
   raise exception 'Comanda já possui estorno registrado' using errcode='55000';end if;
 else
  perform 1 from public.orders o join pitacco_private.local_service_tab_orders l on l.order_id=o.id and l.store_id=o.store_id where l.store_id=p_store and l.tab_id=p_tab order by o.id for update of o;
  select coalesce(sum(m.amount),0),count(*) into manual_total,manual_count from public.manual_payments m join pitacco_private.local_service_tab_orders l on l.order_id=m.order_id and l.store_id=m.store_id where l.store_id=p_store and l.tab_id=p_tab;
  select coalesce(sum(m.amount),0),count(*) into ledger_total,ledger_count from public.store_payment_receipts m join pitacco_private.local_service_tab_orders l on l.order_id=m.order_id and l.store_id=m.store_id where l.store_id=p_store and l.tab_id=p_tab;
  if manual_total<>s.amount or ledger_total<>s.amount or manual_count<>s.order_count or ledger_count<>s.order_count then raise exception 'Recebimentos divergentes; confira o caixa antes de registrar o estorno' using errcode='55000';end if;
  insert into pitacco_private.local_service_refunds(tab_id,store_id,request_id,amount,method,reason,external_reference,confirmed_by) values(p_tab,p_store,p_request,s.amount,s.method,reason_value,reference_value,actor_id) returning * into r;
  insert into public.operation_audit(store_id,actor,action,details) values(p_store,actor_id,'local_service_refund_recorded',jsonb_build_object('tab_id',p_tab,'request_id',p_request,'amount',r.amount,'method',r.method,'reason',r.reason,'external_reference',r.external_reference));
 end if;
 return jsonb_build_object('tab_id',r.tab_id,'status','refunded','amount',r.amount,'method',r.method,'reason',r.reason,'external_reference',r.external_reference,'confirmed_at',r.confirmed_at);
end $refund$;
revoke all on function public.pitacco_local_service_record_refund(uuid,uuid,uuid,bigint,text,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_record_refund(uuid,uuid,uuid,bigint,text,text,boolean) to authenticated;

create or replace function public.pitacco_local_service_refund_status(p_store uuid,p_tab uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $status$
declare r pitacco_private.local_service_refunds%rowtype;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if not exists(select 1 from pitacco_private.local_service_settlements where store_id=p_store and tab_id=p_tab) then raise exception 'Recebimento indisponível' using errcode='42501';end if;
 select * into r from pitacco_private.local_service_refunds where store_id=p_store and tab_id=p_tab;
 if not found then return jsonb_build_object('status','not_refunded');end if;
 return jsonb_build_object('tab_id',r.tab_id,'status','refunded','amount',r.amount,'method',r.method,'reason',r.reason,'external_reference',r.external_reference,'confirmed_at',r.confirmed_at);
end $status$;
revoke all on function public.pitacco_local_service_refund_status(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_refund_status(uuid,uuid) to authenticated;

-- Strict allowlist: this anti-abuse policy belongs only to own orders.
-- Marketplace origin is independent from the delivery/logistics provider.
create or replace function pitacco_private.flex_own_reversal_source(p_source text)
returns boolean language sql immutable set search_path='' as $own$
 select coalesce(p_source='proprio',false);
$own$;
revoke all on function pitacco_private.flex_own_reversal_source(text) from public,anon,authenticated,service_role;

-- Internal Flex review, created automatically from a confirmed tab refund.
-- Each order has its own original sale day. No merchant submission/notification.
create table pitacco_private.flex_local_refund_reviews(
 order_id uuid primary key references public.orders(id),
 tab_id uuid not null references pitacco_private.local_service_refunds(tab_id),
 store_id uuid not null references public.stores(id),
 contract_id uuid not null references pitacco_private.commercial_contracts(id),
 sale_at timestamptz not null, refund_at timestamptz not null,
 period_end date not null, product_cents bigint not null check(product_cents>=0),
 same_day boolean not null, reason text not null,
 decision text not null check(decision in ('auto_waived','waived','charge')),
 reviewed_by uuid references auth.users(id), reviewed_at timestamptz,
 review_note text, check(same_day or decision='charge')
);
alter table pitacco_private.flex_local_refund_reviews enable row level security;
revoke all on pitacco_private.flex_local_refund_reviews from public,anon,authenticated,service_role;
create index flex_local_refund_review_queue on pitacco_private.flex_local_refund_reviews(store_id,refund_at desc);
create or replace function pitacco_private.capture_flex_local_refund_review()
returns trigger language plpgsql security definer set search_path='' as $capture$
begin
 insert into pitacco_private.flex_local_refund_reviews(order_id,tab_id,store_id,contract_id,sale_at,refund_at,period_end,product_cents,same_day,reason,decision)
 select o.id,new.tab_id,new.store_id,c.id,o.created_at,new.confirmed_at,
  day_br-((extract(isodow from day_br)::int-3+7)%7)+7,
  pitacco_private.local_refund_original_base(o.id,new.store_id,new.tab_id),
  day_br=(new.confirmed_at at time zone 'America/Sao_Paulo')::date,new.reason,
  case when day_br=(new.confirmed_at at time zone 'America/Sao_Paulo')::date and pitacco_private.local_refund_original_base(o.id,new.store_id,new.tab_id) is not null then 'auto_waived' else 'charge' end
 from pitacco_private.local_service_tab_orders l join public.orders o on o.id=l.order_id and o.store_id=l.store_id
 cross join lateral (select (o.created_at at time zone 'America/Sao_Paulo')::date as day_br) d
 cross join lateral (select cc.id,cc.plan_code,cc.effective_from,cc.terms from pitacco_private.commercial_contracts cc where cc.store_id=o.store_id
 and cc.effective_from<=d.day_br and (cc.valid_from_at is null or cc.valid_from_at<=o.created_at) and (cc.valid_until_at is null or cc.valid_until_at>o.created_at)
 order by cc.effective_from desc,cc.valid_from_at desc nulls last,cc.id limit 1) c
 where l.store_id=new.store_id and l.tab_id=new.tab_id and pitacco_private.flex_own_reversal_source(o.source) and o.status='accepted'
 and o.receipt->>'local_service_closed'='true'
 and coalesce(o.receipt->>'is_test','false')='false' and coalesce(o.receipt->>'test','false')='false' and coalesce(o.receipt->>'ifood_test','false')='false'
 and c.plan_code='free' and day_br>=c.effective_from+coalesce((c.terms->>'trial_days')::int,0);
 return new;
end $capture$;
revoke all on function pitacco_private.capture_flex_local_refund_review() from public,anon,authenticated,service_role;
create trigger capture_flex_local_refund after insert on pitacco_private.local_service_refunds for each row execute function pitacco_private.capture_flex_local_refund_review();
create or replace function pitacco_private.flex_reviewed_local_base(p_order uuid,p_source text,p_receipt jsonb,p_contract uuid,p_period_end date)
returns bigint language sql stable security definer set search_path='' as $base$
 select case when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order and r.contract_id=p_contract and r.period_end=p_period_end and r.same_day and r.decision in ('auto_waived','waived')) then 0
 else pitacco_private.commission_product_base_by_source(p_source,p_receipt) end;
$base$;
revoke all on function pitacco_private.flex_reviewed_local_base(uuid,text,jsonb,uuid,date) from public,anon,authenticated,service_role;
-- Use exactly the same rule in live preview and weekly calculation, preserving legacy periods.
do $patch$
declare d text; a text:='pitacco_private.commission_product_base_by_source(o.source,o.receipt)';
begin
 d:=pg_get_functiondef('pitacco_private.refresh_flex_commission_closings()'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Flex closing anchor changed';end if;
 execute replace(d,a,'pitacco_private.flex_reviewed_local_base(o.id,o.source,o.receipt,c.id,wed)');
 d:=pg_get_functiondef('pitacco_private.commercial_amount_calculate(uuid,date)'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Flex preview anchor changed';end if;
 execute replace(d,a,'pitacco_private.flex_reviewed_local_base(o.id,o.source,o.receipt,c.id,period_end)');
end $patch$;
create or replace function public.pitacco_owner_decide_flex_refund(p_order uuid,p_decision text,p_note text)
returns void language plpgsql security definer set search_path='' as $decide$
declare r pitacco_private.flex_local_refund_reviews%rowtype;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) or coalesce(auth.jwt()->>'aal','')<>'aal2' then raise exception 'Sem permissão ou segundo fator' using errcode='42501';end if;
 if p_decision is null or p_decision not in ('waived','charge') or char_length(btrim(coalesce(p_note,''))) not between 3 and 500 then raise exception 'Decisão inválida' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 select * into r from pitacco_private.flex_local_refund_reviews where order_id=p_order for update;
 if not found then raise exception 'Estorno indisponível' using errcode='22023';end if;
 if not r.same_day and p_decision='waived' then raise exception 'Estorno posterior não abate comissão' using errcode='22023';end if;
 if exists(select 1 from pitacco_private.commercial_invoices i where i.contract_id=r.contract_id and i.kind='commission' and i.period_end=r.period_end) then raise exception 'Fatura já emitida; conciliação administrativa separada necessária' using errcode='55000';end if;
 update pitacco_private.flex_local_refund_reviews set decision=p_decision,reviewed_by=auth.uid(),reviewed_at=now(),review_note=btrim(p_note) where order_id=p_order;
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details) values(r.store_id,auth.uid(),'flex_refund_reviewed',jsonb_build_object('order_id',p_order,'previous',r.decision,'decision',p_decision,'reason',btrim(p_note)));
end $decide$;
revoke all on function public.pitacco_owner_decide_flex_refund(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_decide_flex_refund(uuid,text,text) to authenticated;

-- Extend the private review queue to confirmed sales outside local service.
-- Never create a commission on a merely pending/unpaid and unfulfilled order.
alter table pitacco_private.flex_local_refund_reviews alter column tab_id drop not null, alter column product_cents drop not null;
alter table pitacco_private.flex_local_refund_reviews add column event_kind text not null default 'tab_refund' check(event_kind in ('tab_refund','order_cancelled','order_refunded'));
create or replace function pitacco_private.capture_flex_order_reversal()
returns trigger language plpgsql security definer set search_path='' as $capture$
declare c pitacco_private.commercial_contracts%rowtype; day_br date; event_at timestamptz:=clock_timestamp(); same boolean; kind text; cents bigint; reason_value text;
begin
 if not pitacco_private.flex_own_reversal_source(old.source) or old.status<>'accepted' or exists(select 1 from pitacco_private.local_service_tab_orders l where l.order_id=old.id) then return new;end if;
 if coalesce(old.receipt->>'is_test','false')<>'false' or coalesce(old.receipt->>'test','false')<>'false' or coalesce(old.receipt->>'ifood_test','false')<>'false' then return new;end if;
 if new.status in ('cancelled','rejected') and old.status is distinct from new.status then kind:='order_cancelled';
 elsif lower(coalesce(new.receipt->>'payment_status','')) in ('refunded','estornado') and lower(coalesce(old.receipt->>'payment_status','')) not in ('refunded','estornado') then kind:='order_refunded';
 else return new;end if;
 -- Paid POS or a fulfilled order is a realized sale. A mere cancellation
 -- before payment/fulfillment is not a new billable event.
 if not (coalesce(old.preparation_status,'')='completed' or lower(coalesce(old.receipt->>'payment_status','')) in ('paid','paid_manual','pago')
  or exists(select 1 from public.manual_payments m where m.order_id=old.id and m.store_id=old.store_id)
  or exists(select 1 from public.deliveries d where d.order_id=old.id and d.store_id=old.store_id and d.status='entregue')) then return new;end if;
 day_br:=(old.created_at at time zone 'America/Sao_Paulo')::date;
 select * into c from pitacco_private.commercial_contracts cc where cc.store_id=old.store_id and cc.effective_from<=day_br
 and (cc.valid_from_at is null or cc.valid_from_at<=old.created_at) and (cc.valid_until_at is null or cc.valid_until_at>old.created_at)
 order by cc.effective_from desc,cc.valid_from_at desc nulls last,cc.id limit 1;
 if not found or c.plan_code<>'free' or day_br<c.effective_from+coalesce((c.terms->>'trial_days')::int,0) then return new;end if;
 same:=day_br=(event_at at time zone 'America/Sao_Paulo')::date;
 cents:=pitacco_private.commission_product_base_by_source(old.source,old.receipt);
 reason_value:=left(coalesce(nullif(btrim(new.receipt->>'cancel_reason'),''),nullif(btrim(new.receipt->>'cancellation_reason'),''),nullif(btrim(new.receipt->>'refund_reason'),''),'Motivo não registrado na operação'),500);
 insert into pitacco_private.flex_local_refund_reviews(order_id,tab_id,store_id,contract_id,sale_at,refund_at,period_end,product_cents,same_day,reason,decision,event_kind)
 values(old.id,null,old.store_id,c.id,old.created_at,event_at,day_br-((extract(isodow from day_br)::int-3+7)%7)+7,cents,same,reason_value,case when same and cents is not null then 'auto_waived' else 'charge' end,kind)
 on conflict(order_id) do nothing;
 return new;
end $capture$;
revoke all on function pitacco_private.capture_flex_order_reversal() from public,anon,authenticated,service_role;
create trigger capture_flex_order_reversal before update of status,receipt on public.orders for each row execute function pitacco_private.capture_flex_order_reversal();

-- The existing cancellation RPC writes its reason after updating the order.
-- Read that authoritative audit event automatically, without merchant follow-up.
create or replace function pitacco_private.capture_flex_reversal_reason()
returns trigger language plpgsql security definer set search_path='' as $reason$
begin
 if new.action='order_cancelled' and new.order_id is not null and char_length(btrim(coalesce(new.details->>'reason','')))>=3 then
  update pitacco_private.flex_local_refund_reviews set reason=left(btrim(new.details->>'reason'),500)
  where order_id=new.order_id and store_id=new.store_id and event_kind='order_cancelled' and reason='Motivo não registrado na operação';
 end if;
 return new;
end $reason$;
revoke all on function pitacco_private.capture_flex_reversal_reason() from public,anon,authenticated,service_role;
create trigger capture_flex_reversal_reason after insert on public.operation_audit for each row execute function pitacco_private.capture_flex_reversal_reason();

-- Generic reversed sales are removed from the mutable order scan and added
-- once from their protected snapshot, regardless of the current order status.
-- Older frozen periods retain their previous calculation.
create or replace function pitacco_private.flex_has_generic_reversal(p_order uuid,p_contract uuid,p_period_end date)
returns boolean language sql stable security definer set search_path='' as $has$
 select not pitacco_private.flex_commission_legacy_period(p_contract,p_period_end) and exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order and r.contract_id=p_contract and r.period_end=p_period_end and r.tab_id is null);
$has$;
revoke all on function pitacco_private.flex_has_generic_reversal(uuid,uuid,date) from public,anon,authenticated,service_role;

do $patch$
declare d text; a text; b text;
begin
 d:=pg_get_functiondef('pitacco_private.refresh_flex_commission_closings()'::regprocedure);
 a:='from public.orders o where o.store_id=c.store_id';
 b:='due:=(wed+time ''23:59'')';
 if strpos(d,a)=0 or strpos(d,b)=0 then raise exception 'Flex generic closing anchor changed';end if;
 d:=replace(d,a,a||' and not pitacco_private.flex_has_generic_reversal(o.id,c.id,wed)');
 d:=replace(d,b,$add$
   if not pitacco_private.flex_commission_legacy_period(c.id,wed) then
    select base+coalesce(sum(r.product_cents) filter(where r.decision='charge'),0),
    unknown+count(*) filter(where r.decision='charge' and r.product_cents is null)
    into base,unknown from pitacco_private.flex_local_refund_reviews r
    where r.contract_id=c.id and r.store_id=c.store_id and r.period_end=wed and r.tab_id is null and r.sale_at>=lo and r.sale_at<hi;
   end if;
   $add$||b);
 execute d;
 d:=pg_get_functiondef('pitacco_private.commercial_amount_calculate(uuid,date)'::regprocedure);
 a:='from public.orders o where o.store_id=p_store';
 b:='commission:=round(base::numeric*rate/10000)::bigint;';
 if strpos(d,a)=0 or strpos(d,b)=0 then raise exception 'Flex generic preview anchor changed';end if;
 d:=replace(d,a,a||' and not pitacco_private.flex_has_generic_reversal(o.id,c.id,period_end)');
 d:=replace(d,b,$add$
 if rate>0 and not pitacco_private.flex_commission_legacy_period(c.id,period_end) then
  select base+coalesce(sum(r.product_cents) filter(where r.decision='charge'),0),
   unknown+count(*) filter(where r.decision='charge' and r.product_cents is null),
   count_orders+count(*) filter(where r.decision='charge')
  into base,unknown,count_orders from pitacco_private.flex_local_refund_reviews r
  where r.contract_id=c.id and r.store_id=p_store and r.period_end=period_end and r.tab_id is null
  and r.sale_at>=greatest(greatest(period_start,c.effective_from,trial_end)::timestamp at time zone 'America/Sao_Paulo',c.valid_from_at)
  and r.sale_at<least((period_start+7)::timestamp at time zone 'America/Sao_Paulo',coalesce(c.valid_until_at,'infinity'::timestamptz)) and r.sale_at<=now();
 end if;
 $add$||b);
 -- Qualify the PL/pgSQL variable where it shares the snapshot column name.
 d:=replace(d,'r.period_end=period_end and r.tab_id','r.period_end=commercial_amount_calculate.period_end and r.tab_id');
 -- The function block label is the function name, but period_end is local.
 -- Avoid relying on implicit variable-conflict settings by using a labeled block.
 d:=replace(d,'r.period_end=commercial_amount_calculate.period_end','r.period_end=(period_start+7)');
 execute d;
end $patch$;

-- Capture the exact rounded commission at invoice issuance. A later decision
-- is an internal adjustment against that baseline, never a second invoice.
create table pitacco_private.flex_invoice_review_baselines(
 invoice_id uuid primary key references pitacco_private.commercial_invoices(id) on delete restrict,
 contract_id uuid not null references pitacco_private.commercial_contracts(id),
 period_end date not null, base_cents bigint not null check(base_cents>=0),
 rate_bps integer not null check(rate_bps between 1 and 10000),
 invoice_cents bigint not null check(invoice_cents>=0),
 unique(contract_id,period_end)
);
create table pitacco_private.flex_invoice_review_items(
 order_id uuid primary key references pitacco_private.flex_local_refund_reviews(order_id),
 invoice_id uuid not null references pitacco_private.flex_invoice_review_baselines(invoice_id),
 original_decision text not null check(original_decision in ('auto_waived','waived','charge')),
 product_cents bigint not null check(product_cents>=0)
);
create table pitacco_private.flex_invoice_review_adjustments(
 invoice_id uuid primary key references pitacco_private.flex_invoice_review_baselines(invoice_id),
 delta_cents bigint not null,
 state text not null check(state in ('pending_reconciliation','no_difference')),
 updated_at timestamptz not null default now(),
 updated_by uuid not null references auth.users(id)
);
alter table pitacco_private.flex_invoice_review_baselines enable row level security;
alter table pitacco_private.flex_invoice_review_items enable row level security;
alter table pitacco_private.flex_invoice_review_adjustments enable row level security;
revoke all on pitacco_private.flex_invoice_review_baselines,pitacco_private.flex_invoice_review_items,pitacco_private.flex_invoice_review_adjustments from public,anon,authenticated,service_role;
create or replace function pitacco_private.capture_flex_invoice_review_baseline()
returns trigger language plpgsql security definer set search_path='' as $capture$
declare c pitacco_private.commercial_contracts%rowtype; b pitacco_private.commercial_closings%rowtype; base_value bigint; rate_value integer;
begin
 if new.kind<>'commission' or pitacco_private.flex_commission_legacy_period(new.contract_id,new.period_end) then return new;end if;
 select * into c from pitacco_private.commercial_contracts where id=new.contract_id;
 if not found or c.plan_code<>'free' then return new;end if;
 select * into b from pitacco_private.commercial_closings where contract_id=new.contract_id and kind=new.kind and period_end=new.period_end;
 if b.state is distinct from 'calculated' or b.amount_cents is distinct from new.amount_cents or coalesce(b.details->>'base_cents','') !~ '^[0-9]+$' then return new;end if;
 -- Capture the rate actually used by this closing, not the original contract rate.
 if coalesce(b.details->>'commission_basis_points','') !~ '^[0-9]{1,5}
 if rate_value is null or rate_value not between 1 and 10000 or round(base_value::numeric*rate_value/10000)::bigint+coalesce((b.details->>'flex_adjustment_cents')::bigint,0)<>new.amount_cents then return new;end if;
 insert into pitacco_private.flex_invoice_review_baselines values(new.id,c.id,new.period_end,base_value,rate_value,round(base_value::numeric*rate_value/10000)::bigint);
 insert into pitacco_private.flex_invoice_review_items(order_id,invoice_id,original_decision,product_cents)
 select r.order_id,new.id,r.decision,r.product_cents
 from pitacco_private.flex_local_refund_reviews r join public.orders o on o.id=r.order_id and o.store_id=r.store_id
 where r.contract_id=c.id and r.period_end=new.period_end and r.product_cents is not null
 and r.sale_at>=greatest((b.period_start::timestamp at time zone 'America/Sao_Paulo'),c.valid_from_at)
 and r.sale_at<least(new.period_end::timestamp at time zone 'America/Sao_Paulo',coalesce(c.valid_until_at,'infinity'::timestamptz))
 and (r.tab_id is null or (o.status='accepted' and (o.preparation_status='completed' or exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status='entregue')) and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status='cancelada')));
 return new;
end $capture$;
revoke all on function pitacco_private.capture_flex_invoice_review_baseline() from public,anon,authenticated,service_role;
create trigger capture_flex_invoice_review_baseline after insert on pitacco_private.commercial_invoices for each row execute function pitacco_private.capture_flex_invoice_review_baseline();

-- Once invoiced, keep using the decision that actually entered the original
-- invoice for those captured orders. Post-invoice reviews are a separate ledger.
create or replace function pitacco_private.flex_invoice_effective_decision(p_order uuid,p_current text)
returns text language sql stable security definer set search_path='' as $decision$
 select coalesce((select i.original_decision from pitacco_private.flex_invoice_review_items i where i.order_id=p_order),p_current);
$decision$;
revoke all on function pitacco_private.flex_invoice_effective_decision(uuid,text) from public,anon,authenticated,service_role;
create or replace function pitacco_private.flex_reviewed_local_base(p_order uuid,p_source text,p_receipt jsonb,p_contract uuid,p_period_end date)
returns bigint language sql stable security definer set search_path='' as $base$
 select case when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order and r.contract_id=p_contract and r.period_end=p_period_end and r.same_day and pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision) in ('auto_waived','waived')) then 0
 else pitacco_private.commission_product_base_by_source(p_source,p_receipt) end;
$base$;
do $patch$
declare d text; a text:='r.decision=''charge''';
begin
 d:=pg_get_functiondef('pitacco_private.refresh_flex_commission_closings()'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Flex snapshot closing anchor changed';end if;
 execute replace(d,a,'pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge''');
 d:=pg_get_functiondef('pitacco_private.commercial_amount_calculate(uuid,date)'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Flex snapshot preview anchor changed';end if;
 execute replace(d,a,'pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge''');
end $patch$;

create or replace function public.pitacco_owner_decide_flex_refund(p_order uuid,p_decision text,p_note text)
returns void language plpgsql security definer set search_path='' as $decide$
declare r pitacco_private.flex_local_refund_reviews%rowtype; invoice_value uuid; baseline pitacco_private.flex_invoice_review_baselines%rowtype; difference bigint; delta_base bigint;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) or coalesce(auth.jwt()->>'aal','')<>'aal2' then raise exception 'Sem permissão ou segundo fator' using errcode='42501';end if;
 if p_decision is null or p_decision not in ('waived','charge') or char_length(btrim(coalesce(p_note,''))) not between 3 and 500 then raise exception 'Decisão inválida' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 select * into r from pitacco_private.flex_local_refund_reviews where order_id=p_order for update;
 if not found then raise exception 'Estorno indisponível' using errcode='22023';end if;
 if not r.same_day and p_decision='waived' then raise exception 'Estorno posterior não abate comissão' using errcode='22023';end if;
 if r.product_cents is null then raise exception 'Base original não identificada; conciliação necessária' using errcode='55000';end if;
 select i.id into invoice_value from pitacco_private.commercial_invoices i where i.contract_id=r.contract_id and i.kind='commission' and i.period_end=r.period_end for update;
 if invoice_value is not null then
  select * into baseline from pitacco_private.flex_invoice_review_baselines where invoice_id=invoice_value;
  if not found or not exists(select 1 from pitacco_private.flex_invoice_review_items where invoice_id=invoice_value and order_id=p_order) then
   raise exception 'Fatura sem snapshot deste pedido; conciliação manual necessária' using errcode='55000';end if;
 end if;
 if r.decision=p_decision and r.review_note is not distinct from btrim(p_note) then return;end if;
 update pitacco_private.flex_local_refund_reviews set decision=p_decision,reviewed_by=auth.uid(),reviewed_at=now(),review_note=btrim(p_note) where order_id=p_order;
 if invoice_value is not null then
  difference:=pitacco_private.recalculate_flex_review_delta(invoice_value,auth.uid());
 end if;
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details) values(r.store_id,auth.uid(),'flex_refund_reviewed',jsonb_build_object('order_id',p_order,'previous',r.decision,'decision',p_decision,'reason',btrim(p_note),'invoice_id',invoice_value,'adjustment_cents',difference));
end $decide$;

-- Carry signed differences into a later ordinary Flex invoice on the SAME
-- contract. Applications are immutable and counted once, including reversals
-- of previously applied decisions. Credits that would erase the entire next
-- invoice remain pending for a later cycle; no zero-value invoice is created.
create table pitacco_private.flex_invoice_adjustment_applications(
 source_invoice_id uuid not null references pitacco_private.flex_invoice_review_adjustments(invoice_id),
 target_invoice_id uuid not null references pitacco_private.commercial_invoices(id) deferrable initially deferred,
 contract_id uuid not null references pitacco_private.commercial_contracts(id),
 target_period_end date not null,
 amount_cents bigint not null check(amount_cents<>0),
 applied_at timestamptz not null default now(),
 primary key(source_invoice_id,target_invoice_id),
 check(source_invoice_id<>target_invoice_id)
);
alter table pitacco_private.flex_invoice_adjustment_applications enable row level security;
revoke all on pitacco_private.flex_invoice_adjustment_applications from public,anon,authenticated,service_role;
create index flex_adjustment_target_cycle on pitacco_private.flex_invoice_adjustment_applications(contract_id,target_period_end);
create or replace function pitacco_private.flex_applied_cycle_adjustment(p_contract uuid,p_period_end date)
returns bigint language sql stable security definer set search_path='' as $sum$
 select coalesce(sum(a.amount_cents),0)::bigint from pitacco_private.flex_invoice_adjustment_applications a where a.contract_id=p_contract and a.target_period_end=p_period_end;
$sum$;
revoke all on function pitacco_private.flex_applied_cycle_adjustment(uuid,date) from public,anon,authenticated,service_role;
create or replace function pitacco_private.apply_flex_invoice_adjustments()
returns trigger language plpgsql security definer set search_path='' as $apply$
declare c pitacco_private.commercial_contracts%rowtype; b pitacco_private.commercial_closings%rowtype; rows_value jsonb; delta bigint;
begin
 if new.kind<>'commission' then return new;end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 if exists(select 1 from pitacco_private.commercial_invoices i where i.contract_id=new.contract_id and i.kind=new.kind and i.period_end=new.period_end) then return new;end if;
 select * into c from pitacco_private.commercial_contracts where id=new.contract_id;
 if not found or c.plan_code<>'free' or pitacco_private.flex_commission_legacy_period(c.id,new.period_end) then return new;end if;
 select * into b from pitacco_private.commercial_closings where contract_id=c.id and kind=new.kind and period_end=new.period_end for update;
 if not found or b.state<>'calculated' or b.amount_cents is distinct from new.amount_cents or new.amount_cents<=0 then return new;end if;
 -- Only decisions recorded before this weekly cutoff are eligible.
 with pending as (
 select a.invoice_id,a.delta_cents-coalesce((select sum(x.amount_cents) from pitacco_private.flex_invoice_adjustment_applications x where x.source_invoice_id=a.invoice_id),0) as remaining
 from pitacco_private.flex_invoice_review_adjustments a join pitacco_private.flex_invoice_review_baselines v on v.invoice_id=a.invoice_id
 where v.contract_id=c.id and v.period_end<new.period_end and a.updated_at<new.period_end::timestamp at time zone 'America/Sao_Paulo'
 )
 select coalesce(jsonb_agg(to_jsonb(p) order by p.invoice_id),'[]'::jsonb),coalesce(sum(p.remaining),0) into rows_value,delta from pending p where p.remaining<>0;
 if jsonb_array_length(rows_value)=0 or new.amount_cents+delta<=0 then return new;end if;
 insert into pitacco_private.flex_invoice_adjustment_applications(source_invoice_id,target_invoice_id,contract_id,target_period_end,amount_cents)
 select (v->>'invoice_id')::uuid,new.id,c.id,new.period_end,(v->>'remaining')::bigint from jsonb_array_elements(rows_value) v;
 new.amount_cents:=new.amount_cents+delta;
 update pitacco_private.commercial_closings set amount_cents=new.amount_cents,details=details||jsonb_build_object('flex_adjustment_cents',delta) where contract_id=c.id and kind=new.kind and period_end=new.period_end;
 return new;
end $apply$;
revoke all on function pitacco_private.apply_flex_invoice_adjustments() from public,anon,authenticated,service_role;
create trigger apply_flex_invoice_adjustments before insert on pitacco_private.commercial_invoices for each row execute function pitacco_private.apply_flex_invoice_adjustments();

-- Preserve the applied adjustment during subsequent closing refreshes.
do $patch$
declare d text; a text; b text;
begin
 d:=pg_get_functiondef('pitacco_private.refresh_flex_commission_closings()'::regprocedure);
 a:='round(base::numeric*pitacco_private.flex_cycle_rate(c.store_id,wed,(c.terms->>''commission_basis_points'')::int)/10000)::bigint';
 b:='''base_cents'',base,';
 if strpos(d,a)=0 or strpos(d,b)=0 then raise exception 'Flex carry-forward closing anchor changed';end if;
 d:=replace(d,a,a||'+pitacco_private.flex_applied_cycle_adjustment(c.id,wed)');
 d:=replace(d,b,b||'''flex_adjustment_cents'',pitacco_private.flex_applied_cycle_adjustment(c.id,wed),');
 execute d;
end $patch$;

create or replace function public.pitacco_owner_flex_refund_reviews(p_store uuid default null,p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $list$
declare result jsonb;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_page is null or p_page not between 0 and 100000 then raise exception 'Página inválida' using errcode='22023';end if;
 with rows as (
 select r.*,s.name as store_name,exists(select 1 from pitacco_private.commercial_invoices i where i.contract_id=r.contract_id and i.kind='commission' and i.period_end=r.period_end) as invoice_issued,
 exists(select 1 from pitacco_private.flex_invoice_review_items x where x.order_id=r.order_id) as invoice_reviewable,
 (select a.delta_cents from pitacco_private.flex_invoice_review_adjustments a join pitacco_private.flex_invoice_review_baselines b on b.invoice_id=a.invoice_id where b.contract_id=r.contract_id and b.period_end=r.period_end) as invoice_adjustment_cents,
 (select coalesce(sum(x.amount_cents),0) from pitacco_private.flex_invoice_adjustment_applications x join pitacco_private.flex_invoice_review_baselines b on b.invoice_id=x.source_invoice_id where b.contract_id=r.contract_id and b.period_end=r.period_end) as invoice_applied_cents,
 (select a.delta_cents-coalesce((select sum(x.amount_cents) from pitacco_private.flex_invoice_adjustment_applications x where x.source_invoice_id=a.invoice_id),0) from pitacco_private.flex_invoice_review_adjustments a join pitacco_private.flex_invoice_review_baselines b on b.invoice_id=a.invoice_id where b.contract_id=r.contract_id and b.period_end=r.period_end) as invoice_remaining_cents
 from pitacco_private.flex_local_refund_reviews r join public.stores s on s.id=r.store_id where p_store is null or r.store_id=p_store
 ), page as (select * from rows order by refund_at desc,order_id limit 25 offset p_page*25)
 select jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(page) order by refund_at desc,order_id) from page),'[]'::jsonb),'has_more',(select count(*)>(p_page::bigint+1)*25 from rows)) into result;
 return result;
end $list$;
revoke all on function public.pitacco_owner_flex_refund_reviews(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_flex_refund_reviews(uuid,integer) to authenticated;

-- Issue in chronological order so backlogged cycles cannot consume the
-- available adjustment ahead of an earlier eligible weekly invoice.
do $patch$
declare d text; a text:='on conflict(contract_id,kind,period_end) do nothing';
begin
 d:=pg_get_functiondef('pitacco_private.issue_commercial_invoices()'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Flex invoice issuance anchor changed';end if;
 execute replace(d,a,'order by period_end,contract_id,kind '||a);
end $patch$;

-- Internal descriptive indicators, not a fraud verdict or an automatic
-- commercial decision. Cohort = orders CREATED during the selected period.
-- The numerator contains only reversals actually captured by the review ledger.
create index flex_review_sale_cohort on pitacco_private.flex_local_refund_reviews(sale_at,store_id);
create or replace function public.pitacco_owner_flex_reversal_indicators(p_store uuid default null,p_days integer default 30,p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $indicators$
declare today_br date:=(now() at time zone 'America/Sao_Paulo')::date; start_br date; lo timestamptz; hi timestamptz; result jsonb;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_days is null or p_days not in (7,30,90) or p_page is null or p_page not between 0 and 100000 then raise exception 'Consulta inválida' using errcode='22023';end if;
 start_br:=today_br-p_days+1;
 lo:=start_br::timestamp at time zone 'America/Sao_Paulo';
 hi:=(today_br+1)::timestamp at time zone 'America/Sao_Paulo';
 with cohort as materialized (
  select o.id,o.store_id,c.id as contract_id
  from public.orders o
  cross join lateral (
   select cc.id,cc.plan_code,cc.effective_from,cc.terms
   from pitacco_private.commercial_contracts cc
   where cc.store_id=o.store_id and cc.effective_from<=(o.created_at at time zone 'America/Sao_Paulo')::date
   and (cc.valid_from_at is null or cc.valid_from_at<=o.created_at)
   and (cc.valid_until_at is null or cc.valid_until_at>o.created_at)
   order by cc.effective_from desc,cc.valid_from_at desc nulls last,cc.id limit 1
  ) c
  where o.created_at>=lo and o.created_at<hi and o.created_at<=now()
   and (p_store is null or o.store_id=p_store) and pitacco_private.flex_own_reversal_source(o.source)
   and o.status in ('pending','accepted','cancelled','rejected')
   and coalesce(o.receipt->>'is_test','false')='false' and coalesce(o.receipt->>'test','false')='false' and coalesce(o.receipt->>'ifood_test','false')='false'
   and c.plan_code='free' and (o.created_at at time zone 'America/Sao_Paulo')::date>=c.effective_from+coalesce((c.terms->>'trial_days')::int,0)
 ), totals as (
  select x.store_id,count(*) as order_count,count(r.order_id) as reversal_count,
   count(r.order_id) filter(where r.same_day) as same_day_count,
   count(r.order_id) filter(where not r.same_day) as late_count,
   count(r.order_id) filter(where r.decision='auto_waived') as pending_review_count,
   count(r.order_id) filter(where r.reviewed_at is not null and r.decision='charge') as reviewed_charge_count,
   count(r.order_id) filter(where r.product_cents is null) as unknown_base_count,
   coalesce(sum(r.product_cents),0) as reversed_product_cents,
   coalesce(sum(r.product_cents) filter(where r.decision in ('auto_waived','waived')),0) as waived_product_cents
  from cohort x left join pitacco_private.flex_local_refund_reviews r on r.order_id=x.id and r.store_id=x.store_id and r.contract_id=x.contract_id
  group by x.store_id
 ), rows as materialized (
  select t.*,s.name as store_name,round(100.0*t.reversal_count/nullif(t.order_count,0),2) as reversal_percent,
   (t.reversal_count>=5 and t.reversal_count*100.0>=t.order_count*10.0) or t.late_count>=3 as attention
  from totals t join public.stores s on s.id=t.store_id
 ), page as (
  select * from rows order by attention desc,reversal_percent desc,reversal_count desc,store_id limit 25 offset p_page*25
 )
 select jsonb_build_object('start_date',start_br,'end_date',today_br,'store_count',(select count(*) from rows),
  'attention_count',(select count(*) from rows where attention),'has_more',(select count(*)>(p_page::bigint+1)*25 from rows),
  'rows',coalesce((select jsonb_agg(to_jsonb(page) order by attention desc,reversal_percent desc,reversal_count desc,store_id) from page),'[]'::jsonb))
 into result;
 return result;
end $indicators$;
revoke all on function public.pitacco_owner_flex_reversal_indicators(uuid,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_flex_reversal_indicators(uuid,integer,integer) to authenticated;

-- Partial refund evidence is separate from the existing full-reversal ledger.
-- No merchant-callable writer and no inferred product refund from gross cash.
-- Staging billing uses only verified events. Provider/cashier provenance
-- and mixed full/partial flows still require production validation.
create table pitacco_private.flex_partial_refund_sales(
 order_id uuid primary key references public.orders(id) on delete restrict,
 store_id uuid not null references public.stores(id),
 contract_id uuid not null references pitacco_private.commercial_contracts(id),
 sale_at timestamptz not null,
 original_product_cents bigint not null check(original_product_cents>0),
 original_paid_cents bigint not null check(original_paid_cents>0)
);
create table pitacco_private.flex_partial_refund_events(
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references pitacco_private.flex_partial_refund_sales(order_id) on delete restrict,
 source text not null check(source in ('verified_provider','verified_cashier')),
 event_key text not null check(char_length(event_key) between 1 and 160),
 refund_at timestamptz not null,
 cash_cents bigint not null check(cash_cents>0),
 product_cents bigint check(product_cents>=0 and product_cents<=cash_cents),
 reason text not null check(char_length(reason) between 3 and 500),
 same_day boolean not null,
 decision text not null check(decision in ('auto_waived','waived','charge','unresolved')),
 reviewed_by uuid references auth.users(id),
 reviewed_at timestamptz,
 review_note text,
 recorded_at timestamptz not null default clock_timestamp(),
 unique(source,event_key),
 check(decision not in ('auto_waived','waived') or (same_day and product_cents is not null))
);
alter table pitacco_private.flex_partial_refund_sales enable row level security;
alter table pitacco_private.flex_partial_refund_events enable row level security;
revoke all on pitacco_private.flex_partial_refund_sales,pitacco_private.flex_partial_refund_events from public,anon,authenticated,service_role;
create index flex_partial_refund_event_order on pitacco_private.flex_partial_refund_events(order_id,refund_at);
-- The trusted server calls this only after verifying a real partial refund,
-- its immutable event identity and its product allocation. No client receipt
-- metadata alone is accepted as evidence of payment or refund.
create or replace function pitacco_private.record_verified_flex_partial_refund(p_order uuid,p_source text,p_event_key text,p_refund_at timestamptz,p_cash_cents bigint,p_product_cents bigint,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $record$
declare o public.orders%rowtype; c pitacco_private.commercial_contracts%rowtype; s pitacco_private.flex_partial_refund_sales%rowtype; existing pitacco_private.flex_partial_refund_events%rowtype; day_br date; sale_cents bigint; paid_cents bigint; cash_sum bigint; product_sum bigint; unknown_count bigint; same boolean; result uuid; reason_value text:=btrim(coalesce(p_reason,'')); key_value text:=btrim(coalesce(p_event_key,''));
begin
 if p_order is null or p_source is null or p_source not in ('verified_provider','verified_cashier') or char_length(key_value) not between 1 and 160 or p_refund_at is null or not isfinite(p_refund_at) or p_refund_at>clock_timestamp()
 or p_cash_cents is null or p_cash_cents<=0 or (p_product_cents is not null and (p_product_cents<0 or p_product_cents>p_cash_cents)) or char_length(reason_value) not between 3 and 500 then raise exception 'Evento parcial inválido' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 select * into o from public.orders where id=p_order for update;
 if not found then raise exception 'Pedido indisponível' using errcode='22023';end if;
 select * into existing from pitacco_private.flex_partial_refund_events where source=p_source and event_key=key_value;
 if found then
  if existing.order_id is distinct from p_order or existing.refund_at is distinct from p_refund_at or existing.cash_cents is distinct from p_cash_cents or existing.product_cents is distinct from p_product_cents or existing.reason is distinct from reason_value then raise exception 'Identificador de estorno reutilizado com dados divergentes' using errcode='22023';end if;
  return existing.id;
 end if;
 if not pitacco_private.flex_own_reversal_source(o.source) or p_refund_at<o.created_at or coalesce(o.receipt->>'is_test','false')<>'false' or coalesce(o.receipt->>'test','false')<>'false' or coalesce(o.receipt->>'ifood_test','false')<>'false' then raise exception 'Venda própria não elegível' using errcode='22023';end if;
 if exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=o.id) then raise exception 'Pedido com reversão integral; conciliação específica necessária' using errcode='55000';end if;
 select * into s from pitacco_private.flex_partial_refund_sales where order_id=o.id;
 if not found then
  day_br:=(o.created_at at time zone 'America/Sao_Paulo')::date;
  select * into c from pitacco_private.commercial_contracts cc where cc.store_id=o.store_id and cc.effective_from<=day_br
   and (cc.valid_from_at is null or cc.valid_from_at<=o.created_at) and (cc.valid_until_at is null or cc.valid_until_at>o.created_at)
   order by cc.effective_from desc,cc.valid_from_at desc nulls last,cc.id limit 1;
  if not found or c.plan_code<>'free' or day_br<c.effective_from+coalesce((c.terms->>'trial_days')::int,0) then raise exception 'Venda fora do contrato Flex' using errcode='22023';end if;
  sale_cents:=pitacco_private.commission_product_base_by_source(o.source,o.receipt);
  select round(coalesce(sum(m.amount),0)*100)::bigint into paid_cents from public.store_payment_receipts m where m.order_id=o.id and m.store_id=o.store_id;
  if sale_cents is null or sale_cents<=0 or paid_cents<=0 or o.status<>'accepted' then raise exception 'Base ou recebimento original não identificado' using errcode='55000';end if;
  insert into pitacco_private.flex_partial_refund_sales(order_id,store_id,contract_id,sale_at,original_product_cents,original_paid_cents)
   values(o.id,o.store_id,c.id,o.created_at,sale_cents,paid_cents) returning * into s;
 end if;
 select coalesce(sum(e.cash_cents),0),coalesce(sum(e.product_cents),0),count(*) filter(where e.product_cents is null) into cash_sum,product_sum,unknown_count from pitacco_private.flex_partial_refund_events e where e.order_id=o.id;
 if cash_sum+p_cash_cents>=s.original_paid_cents or product_sum+coalesce(p_product_cents,0)>s.original_product_cents then raise exception 'Limite de estorno parcial atingido; concilie devolução integral separadamente' using errcode='22023';end if;
 -- Conservative bound: unresolved cash may include products. Do not accept
 -- a known allocation that could exceed the original product base.
 if p_product_cents is not null and unknown_count>0 and product_sum+p_product_cents+(select coalesce(sum(e.cash_cents),0) from pitacco_private.flex_partial_refund_events e where e.order_id=o.id and e.product_cents is null)>s.original_product_cents then raise exception 'Alocação anterior indefinida; conciliação necessária' using errcode='55000';end if;
 same:=(s.sale_at at time zone 'America/Sao_Paulo')::date=(p_refund_at at time zone 'America/Sao_Paulo')::date;
 insert into pitacco_private.flex_partial_refund_events(order_id,source,event_key,refund_at,cash_cents,product_cents,reason,same_day,decision)
 values(o.id,p_source,key_value,p_refund_at,p_cash_cents,p_product_cents,reason_value,same,case when p_product_cents is null then 'unresolved' when same then 'auto_waived' else 'charge' end) returning id into result;
 return result;
end $record$;
revoke all on function pitacco_private.record_verified_flex_partial_refund(uuid,text,text,timestamptz,bigint,bigint,text) from public,anon,authenticated,service_role;

create or replace function public.pitacco_owner_flex_partial_refunds(p_store uuid default null,p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $list$
declare result jsonb;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_page is null or p_page not between 0 and 100000 then raise exception 'Página inválida' using errcode='22023';end if;
 with rows as materialized (
  select e.id,e.order_id,s.store_id,st.name as store_name,s.sale_at,e.refund_at,e.cash_cents,e.product_cents,e.reason,e.same_day,e.decision,e.review_note,
   s.original_product_cents,s.original_paid_cents,
   inv.id is not null as invoice_issued,
   exists(select 1 from pitacco_private.flex_partial_invoice_items i where i.event_id=e.id and i.invoice_id=inv.id) as invoice_reviewable,
   (select a.delta_cents-coalesce((select sum(x.amount_cents) from pitacco_private.flex_invoice_adjustment_applications x where x.source_invoice_id=a.invoice_id),0) from pitacco_private.flex_invoice_review_adjustments a where a.invoice_id=inv.id) as invoice_remaining_cents,
   exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=s.order_id) as mixed_reversal,
   case when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=s.order_id) then null else
   s.original_product_cents-coalesce((select sum(x.product_cents) from pitacco_private.flex_partial_refund_events x where x.order_id=s.order_id and x.same_day and x.decision in ('auto_waived','waived')),0) end as candidate_product_base_cents
  from pitacco_private.flex_partial_refund_events e join pitacco_private.flex_partial_refund_sales s on s.order_id=e.order_id join public.stores st on st.id=s.store_id
  left join pitacco_private.commercial_invoices inv on inv.contract_id=s.contract_id and inv.kind='commission'
   and inv.period_end=(s.sale_at at time zone 'America/Sao_Paulo')::date-((extract(isodow from (s.sale_at at time zone 'America/Sao_Paulo')::date)::int-3+7)%7)+7
  where p_store is null or s.store_id=p_store
 ), page as (select * from rows order by refund_at desc,id limit 25 offset p_page*25)
 select jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(page) order by refund_at desc,id) from page),'[]'::jsonb),'has_more',(select count(*)>(p_page::bigint+1)*25 from rows)) into result;
 return result;
end $list$;
create or replace function public.pitacco_owner_decide_flex_partial_refund(p_event uuid,p_decision text,p_note text)
returns void language plpgsql security definer set search_path='' as $decide$
declare e pitacco_private.flex_partial_refund_events%rowtype; s pitacco_private.flex_partial_refund_sales%rowtype; invoice_value uuid; cycle_end date; difference bigint;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) or coalesce(auth.jwt()->>'aal','')<>'aal2' then raise exception 'Sem permissão ou segundo fator' using errcode='42501';end if;
 if p_decision is null or p_decision not in ('waived','charge') or char_length(btrim(coalesce(p_note,''))) not between 3 and 500 then raise exception 'Decisão inválida' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 select * into e from pitacco_private.flex_partial_refund_events where id=p_event for update;
 if not found then raise exception 'Estorno parcial indisponível' using errcode='22023';end if;
 select * into s from pitacco_private.flex_partial_refund_sales where order_id=e.order_id;
 if p_decision='waived' and (not e.same_day or e.product_cents is null) then raise exception 'Abatimento não elegível' using errcode='22023';end if;
 if exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=e.order_id) then raise exception 'Reversões mistas exigem conciliação específica' using errcode='55000';end if;
 cycle_end:=(s.sale_at at time zone 'America/Sao_Paulo')::date;
 cycle_end:=cycle_end-((extract(isodow from cycle_end)::int-3+7)%7)+7;
 select i.id into invoice_value from pitacco_private.commercial_invoices i where i.contract_id=s.contract_id and i.kind='commission' and i.period_end=cycle_end for update;
 if invoice_value is not null and not exists(select 1 from pitacco_private.flex_partial_invoice_items x where x.event_id=p_event and x.invoice_id=invoice_value) then raise exception 'Evento sem snapshot da fatura; conciliação manual necessária' using errcode='55000';end if;
 if e.decision=p_decision and e.review_note is not distinct from btrim(p_note) then return;end if;
 update pitacco_private.flex_partial_refund_events set decision=p_decision,review_note=btrim(p_note),reviewed_by=auth.uid(),reviewed_at=clock_timestamp() where id=p_event;
 if invoice_value is not null then difference:=pitacco_private.recalculate_flex_review_delta(invoice_value,auth.uid());end if;
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details) values(s.store_id,auth.uid(),'flex_partial_refund_reviewed',jsonb_build_object('order_id',s.order_id,'event_id',p_event,'previous',e.decision,'decision',p_decision,'reason',btrim(p_note),'invoice_id',invoice_value,'adjustment_cents',difference));
end $decide$;
revoke all on function public.pitacco_owner_flex_partial_refunds(uuid,integer),public.pitacco_owner_decide_flex_partial_refund(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_flex_partial_refunds(uuid,integer),public.pitacco_owner_decide_flex_partial_refund(uuid,text,text) to authenticated;

-- Verified partial events can affect only the original own-order cycle.
-- An issued invoice freezes the exact event decisions used at issuance.
create table pitacco_private.flex_partial_invoice_items(
 event_id uuid primary key references pitacco_private.flex_partial_refund_events(id),
 invoice_id uuid not null references pitacco_private.flex_invoice_review_baselines(invoice_id),
 original_waived_cents bigint not null check(original_waived_cents>=0)
);
alter table pitacco_private.flex_partial_invoice_items enable row level security;
revoke all on pitacco_private.flex_partial_invoice_items from public,anon,authenticated,service_role;
create index flex_partial_invoice_items_invoice on pitacco_private.flex_partial_invoice_items(invoice_id);

create or replace function pitacco_private.flex_partial_order_base(p_order uuid,p_contract uuid,p_period_end date)
returns bigint language sql stable security definer set search_path='' as $base$
 select s.original_product_cents-coalesce((
  select sum(case when inv.id is not null then coalesce(i.original_waived_cents,0)
                  when e.same_day and e.decision in ('auto_waived','waived') then coalesce(e.product_cents,0)
                  else 0 end)
  from pitacco_private.flex_partial_refund_events e
  left join pitacco_private.flex_partial_invoice_items i on i.event_id=e.id and i.invoice_id=inv.id
  where e.order_id=s.order_id
 ),0)::bigint
 from pitacco_private.flex_partial_refund_sales s
 left join pitacco_private.commercial_invoices inv on inv.contract_id=s.contract_id and inv.kind='commission' and inv.period_end=p_period_end
 where s.order_id=p_order and s.contract_id=p_contract
 and (s.sale_at at time zone 'America/Sao_Paulo')::date>=p_period_end-7
 and (s.sale_at at time zone 'America/Sao_Paulo')::date<p_period_end;
$base$;
revoke all on function pitacco_private.flex_partial_order_base(uuid,uuid,date) from public,anon,authenticated,service_role;

create or replace function pitacco_private.flex_reviewed_local_base(p_order uuid,p_source text,p_receipt jsonb,p_contract uuid,p_period_end date)
returns bigint language sql stable security definer set search_path='' as $base$
 select case
 when pitacco_private.flex_own_reversal_source(p_source) and exists(select 1 from pitacco_private.flex_partial_refund_sales s where s.order_id=p_order and s.contract_id=p_contract)
 then case when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order) then null
 else pitacco_private.flex_partial_order_base(p_order,p_contract,p_period_end) end
 when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order and r.contract_id=p_contract and r.period_end=p_period_end and r.same_day and pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision) in ('auto_waived','waived')) then 0
 when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order and r.contract_id=p_contract and r.period_end=p_period_end and r.tab_id is not null)
 then (select r.product_cents from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order and r.contract_id=p_contract and r.period_end=p_period_end and r.tab_id is not null)
 else pitacco_private.commission_product_base_by_source(p_source,p_receipt) end;
$base$;
-- Generic full reversals bypass the normal order scan. Mixed events must
-- instead hold the cycle for reconciliation, not double-apply abatements.
do $patch$
declare d text; a text; b text; fn regprocedure;
begin
 foreach fn in array array['pitacco_private.refresh_flex_commission_closings()'::regprocedure,'pitacco_private.commercial_amount_calculate(uuid,date)'::regprocedure] loop
  d:=pg_get_functiondef(fn);
  a:='sum(r.product_cents) filter(where pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge'')';
  b:='count(*) filter(where pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge'' and r.product_cents is null)';
  if strpos(d,a)=0 or strpos(d,b)=0 then raise exception 'Partial mixed reversal anchor changed';end if;
  d:=replace(d,a,'sum(r.product_cents) filter(where pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge'' and not exists(select 1 from pitacco_private.flex_partial_refund_sales ps where ps.order_id=r.order_id))');
  d:=replace(d,b,'count(*) filter(where (pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge'' and r.product_cents is null) or exists(select 1 from pitacco_private.flex_partial_refund_sales ps where ps.order_id=r.order_id))');
  execute d;
 end loop;
end $patch$;

create or replace function pitacco_private.capture_flex_partial_invoice_items()
returns trigger language plpgsql security definer set search_path='' as $capture$
declare b pitacco_private.commercial_closings%rowtype; c pitacco_private.commercial_contracts%rowtype;
begin
 if new.kind<>'commission' or not exists(select 1 from pitacco_private.flex_invoice_review_baselines v where v.invoice_id=new.id) then return new;end if;
 select * into b from pitacco_private.commercial_closings where contract_id=new.contract_id and kind=new.kind and period_end=new.period_end;
 select * into c from pitacco_private.commercial_contracts where id=new.contract_id;
 insert into pitacco_private.flex_partial_invoice_items(event_id,invoice_id,original_waived_cents)
 select e.id,new.id,case when e.same_day and e.decision in ('auto_waived','waived') then coalesce(e.product_cents,0) else 0 end
 from pitacco_private.flex_partial_refund_events e join pitacco_private.flex_partial_refund_sales s on s.order_id=e.order_id
 join public.orders o on o.id=s.order_id and o.store_id=s.store_id
 where s.contract_id=new.contract_id
 and s.sale_at>=greatest(b.period_start::timestamp at time zone 'America/Sao_Paulo',c.valid_from_at)
 and s.sale_at<least(new.period_end::timestamp at time zone 'America/Sao_Paulo',coalesce(c.valid_until_at,'infinity'::timestamptz))
 and pitacco_private.flex_own_reversal_source(o.source) and o.status='accepted'
 and coalesce(o.receipt->>'is_test','false')='false' and coalesce(o.receipt->>'test','false')='false' and coalesce(o.receipt->>'ifood_test','false')='false'
 and (o.preparation_status='completed' or exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status='entregue'))
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status='cancelada')
 and not exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=o.id);
 return new;
end $capture$;
revoke all on function pitacco_private.capture_flex_partial_invoice_items() from public,anon,authenticated,service_role;
-- Alphabetical trigger order: after the original invoice baseline is captured.
create trigger z_capture_flex_partial_invoice_items after insert on pitacco_private.commercial_invoices for each row execute function pitacco_private.capture_flex_partial_invoice_items();

-- Both review RPCs must recompute ONE combined delta per source invoice.
create or replace function pitacco_private.recalculate_flex_review_delta(p_invoice uuid,p_actor uuid)
returns bigint language plpgsql security definer set search_path='' as $delta$
declare v pitacco_private.flex_invoice_review_baselines%rowtype; full_delta bigint; partial_delta bigint; difference bigint;
begin
 select * into v from pitacco_private.flex_invoice_review_baselines where invoice_id=p_invoice;
 if not found then raise exception 'Fatura sem base original' using errcode='55000';end if;
 if exists(select 1 from pitacco_private.flex_partial_invoice_items i join pitacco_private.flex_partial_refund_events e on e.id=i.event_id join pitacco_private.flex_local_refund_reviews r on r.order_id=e.order_id where i.invoice_id=p_invoice)
 or exists(select 1 from pitacco_private.flex_invoice_review_items i join pitacco_private.flex_partial_refund_sales s on s.order_id=i.order_id where i.invoice_id=p_invoice)
 then raise exception 'Fatura com reversões mistas; conciliação específica necessária' using errcode='55000';end if;
 select coalesce(sum(i.product_cents*(case when r.decision='charge' then 1 else 0 end-case when i.original_decision='charge' then 1 else 0 end)),0)
 into full_delta from pitacco_private.flex_invoice_review_items i join pitacco_private.flex_local_refund_reviews r on r.order_id=i.order_id where i.invoice_id=p_invoice;
 select coalesce(sum(i.original_waived_cents-case when e.same_day and e.decision in ('auto_waived','waived') then coalesce(e.product_cents,0) else 0 end),0)
 into partial_delta from pitacco_private.flex_partial_invoice_items i join pitacco_private.flex_partial_refund_events e on e.id=i.event_id where i.invoice_id=p_invoice;
 if v.base_cents+full_delta+partial_delta<0 then raise exception 'Ajuste supera base original' using errcode='55000';end if;
 difference:=round((v.base_cents+full_delta+partial_delta)::numeric*v.rate_bps/10000)::bigint-v.invoice_cents;
 insert into pitacco_private.flex_invoice_review_adjustments(invoice_id,delta_cents,state,updated_by)
 values(p_invoice,difference,case when difference=0 then 'no_difference' else 'pending_reconciliation' end,p_actor)
 on conflict(invoice_id) do update set delta_cents=excluded.delta_cents,state=excluded.state,updated_by=excluded.updated_by,updated_at=clock_timestamp();
 return difference;
end $delta$;
revoke all on function pitacco_private.recalculate_flex_review_delta(uuid,uuid) from public,anon,authenticated,service_role;

-- Source adapter for the existing cashier refund workflow: operate on the
-- committed settlement and its recorded payment receipts, never on a client
-- supplied timestamp or a request to reduce Flex commission.
-- Cashier confirmation remains a declaration of a real external refund,
-- NOT independent proof from a payment provider.
create or replace function pitacco_private.local_refund_original_base(p_order uuid,p_store uuid,p_tab uuid)
returns bigint language sql stable security definer set search_path='' as $base$
 select case
 when o.receipt->>'local_service_base_total' ~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 and pitacco_private.commission_product_base_by_source(o.source,o.receipt) is not null
 then least(round((o.receipt->>'local_service_base_total')::numeric*100)::bigint,
 pitacco_private.commission_product_base_by_source(o.source,o.receipt))
 else null end
 from public.orders o join pitacco_private.local_service_tab_orders l on l.order_id=o.id and l.store_id=o.store_id
 join pitacco_private.local_service_settlements s on s.tab_id=l.tab_id and s.store_id=l.store_id
 where o.id=p_order and o.store_id=p_store and l.tab_id=p_tab
 and pitacco_private.flex_own_reversal_source(o.source)
 and o.status='accepted' and o.receipt->>'local_service_closed'='true'
 and exists(select 1 from public.manual_payments m where m.order_id=o.id and m.store_id=o.store_id)
 and exists(select 1 from public.store_payment_receipts m where m.order_id=o.id and m.store_id=o.store_id);
$base$;
revoke all on function pitacco_private.local_refund_original_base(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Financial reversals must not create inventory receipts. In particular a
-- financial refund cannot unlock physical return of prepared food or open
-- drinks. Existing physical-return RPC continues to require its own evidence.
-- Guard the full local reversal against duplicate financial outflows when
-- a verified partial event already exists for a linked order.
create or replace function pitacco_private.guard_local_refund_after_partial()
returns trigger language plpgsql security definer set search_path='' as $guard$
begin
 if exists(select 1 from pitacco_private.local_service_tab_orders l
  join pitacco_private.flex_partial_refund_sales s on s.order_id=l.order_id and s.store_id=l.store_id
  join pitacco_private.flex_partial_refund_events e on e.order_id=s.order_id
  where l.tab_id=new.tab_id and l.store_id=new.store_id) then
  raise exception 'Comanda com devolução parcial registrada; concilie apenas o saldo restante antes de novo estorno' using errcode='55000';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.guard_local_refund_after_partial() from public,anon,authenticated,service_role;
create trigger guard_local_refund_after_partial before insert on pitacco_private.local_service_refunds for each row execute function pitacco_private.guard_local_refund_after_partial();

-- Cash-basis breakdown of closed tabs, not extra revenue. Read the immutable
-- settlement snapshots rather than multiplying rows through the order join.
create or replace function public.pitacco_local_service_financial_breakdown(p_store uuid,p_start date,p_end date)
returns jsonb language plpgsql stable security definer set search_path='' as $report$
declare result jsonb; lower_bound timestamptz; upper_bound timestamptz;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) or p_end<p_start or p_end-p_start>366 then raise exception 'Informe um período válido de até 367 dias' using errcode='22023';end if;
 lower_bound:=p_start::timestamp at time zone 'America/Sao_Paulo';
 upper_bound:=(p_end+1)::timestamp at time zone 'America/Sao_Paulo';
 with settled as (
  select s.amount,coalesce(s.base_amount,s.amount) as base,s.service_amount,
   s.amount-coalesce(s.base_amount,s.amount)-s.service_amount as adjustment
  from pitacco_private.local_service_settlements s
  join pitacco_private.local_service_tabs t on t.id=s.tab_id and t.store_id=s.store_id
  where s.store_id=p_store and t.status='closed' and s.confirmed_at>=lower_bound and s.confirmed_at<upper_bound
 )
 select jsonb_build_object('closed_count',count(*),'base_amount',coalesce(sum(base),0),
 'service_amount',coalesce(sum(service_amount),0),'service_count',count(*) filter(where service_amount>0),
 'payment_increase',coalesce(sum(greatest(adjustment,0)),0),'increase_count',count(*) filter(where adjustment>0),
 'payment_discount',coalesce(sum(greatest(-adjustment,0)),0),'discount_count',count(*) filter(where adjustment<0),
 'received_amount',coalesce(sum(amount),0)) into result from settled;
 -- Refunds are cash outflows on their own confirmation date, not a rewrite
 -- of the historical receipt. Net can be negative on refund-only days.
 return result||(select jsonb_build_object('refund_count',count(*),'refund_amount',coalesce(sum(r.amount),0),
 'net_received_amount',(result->>'received_amount')::numeric-coalesce(sum(r.amount),0))
 from pitacco_private.local_service_refunds r where r.store_id=p_store and r.confirmed_at>=lower_bound and r.confirmed_at<upper_bound);
end $report$;
revoke all on function public.pitacco_local_service_financial_breakdown(uuid,date,date) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_financial_breakdown(uuid,date,date) to authenticated;
create index local_service_settlement_financial_period on pitacco_private.local_service_settlements(store_id,confirmed_at);

notify pgrst,'reload schema';
commit;
 then return new;end if;
 base_value:=(b.details->>'base_cents')::bigint;rate_value:=(b.details->>'commission_basis_points')::int;
 if rate_value is null or rate_value not between 1 and 10000 or round(base_value::numeric*rate_value/10000)::bigint+coalesce((b.details->>'flex_adjustment_cents')::bigint,0)<>new.amount_cents then return new;end if;
 insert into pitacco_private.flex_invoice_review_baselines values(new.id,c.id,new.period_end,base_value,rate_value,round(base_value::numeric*rate_value/10000)::bigint);
 insert into pitacco_private.flex_invoice_review_items(order_id,invoice_id,original_decision,product_cents)
 select r.order_id,new.id,r.decision,r.product_cents
 from pitacco_private.flex_local_refund_reviews r join public.orders o on o.id=r.order_id and o.store_id=r.store_id
 where r.contract_id=c.id and r.period_end=new.period_end and r.product_cents is not null
 and r.sale_at>=greatest((b.period_start::timestamp at time zone 'America/Sao_Paulo'),c.valid_from_at)
 and r.sale_at<least(new.period_end::timestamp at time zone 'America/Sao_Paulo',coalesce(c.valid_until_at,'infinity'::timestamptz))
 and (r.tab_id is null or (o.status='accepted' and (o.preparation_status='completed' or exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status='entregue')) and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status='cancelada')));
 return new;
end $capture$;
revoke all on function pitacco_private.capture_flex_invoice_review_baseline() from public,anon,authenticated,service_role;
create trigger capture_flex_invoice_review_baseline after insert on pitacco_private.commercial_invoices for each row execute function pitacco_private.capture_flex_invoice_review_baseline();

-- Once invoiced, keep using the decision that actually entered the original
-- invoice for those captured orders. Post-invoice reviews are a separate ledger.
create or replace function pitacco_private.flex_invoice_effective_decision(p_order uuid,p_current text)
returns text language sql stable security definer set search_path='' as $decision$
 select coalesce((select i.original_decision from pitacco_private.flex_invoice_review_items i where i.order_id=p_order),p_current);
$decision$;
revoke all on function pitacco_private.flex_invoice_effective_decision(uuid,text) from public,anon,authenticated,service_role;
create or replace function pitacco_private.flex_reviewed_local_base(p_order uuid,p_source text,p_receipt jsonb,p_contract uuid,p_period_end date)
returns bigint language sql stable security definer set search_path='' as $base$
 select case when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order and r.contract_id=p_contract and r.period_end=p_period_end and r.same_day and pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision) in ('auto_waived','waived')) then 0
 else pitacco_private.commission_product_base_by_source(p_source,p_receipt) end;
$base$;
do $patch$
declare d text; a text:='r.decision=''charge''';
begin
 d:=pg_get_functiondef('pitacco_private.refresh_flex_commission_closings()'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Flex snapshot closing anchor changed';end if;
 execute replace(d,a,'pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge''');
 d:=pg_get_functiondef('pitacco_private.commercial_amount_calculate(uuid,date)'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Flex snapshot preview anchor changed';end if;
 execute replace(d,a,'pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge''');
end $patch$;

create or replace function public.pitacco_owner_decide_flex_refund(p_order uuid,p_decision text,p_note text)
returns void language plpgsql security definer set search_path='' as $decide$
declare r pitacco_private.flex_local_refund_reviews%rowtype; invoice_value uuid; baseline pitacco_private.flex_invoice_review_baselines%rowtype; difference bigint; delta_base bigint;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) or coalesce(auth.jwt()->>'aal','')<>'aal2' then raise exception 'Sem permissão ou segundo fator' using errcode='42501';end if;
 if p_decision is null or p_decision not in ('waived','charge') or char_length(btrim(coalesce(p_note,''))) not between 3 and 500 then raise exception 'Decisão inválida' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 select * into r from pitacco_private.flex_local_refund_reviews where order_id=p_order for update;
 if not found then raise exception 'Estorno indisponível' using errcode='22023';end if;
 if not r.same_day and p_decision='waived' then raise exception 'Estorno posterior não abate comissão' using errcode='22023';end if;
 if r.product_cents is null then raise exception 'Base original não identificada; conciliação necessária' using errcode='55000';end if;
 select i.id into invoice_value from pitacco_private.commercial_invoices i where i.contract_id=r.contract_id and i.kind='commission' and i.period_end=r.period_end for update;
 if invoice_value is not null then
  select * into baseline from pitacco_private.flex_invoice_review_baselines where invoice_id=invoice_value;
  if not found or not exists(select 1 from pitacco_private.flex_invoice_review_items where invoice_id=invoice_value and order_id=p_order) then
   raise exception 'Fatura sem snapshot deste pedido; conciliação manual necessária' using errcode='55000';end if;
 end if;
 if r.decision=p_decision and r.review_note is not distinct from btrim(p_note) then return;end if;
 update pitacco_private.flex_local_refund_reviews set decision=p_decision,reviewed_by=auth.uid(),reviewed_at=now(),review_note=btrim(p_note) where order_id=p_order;
 if invoice_value is not null then
  difference:=pitacco_private.recalculate_flex_review_delta(invoice_value,auth.uid());
 end if;
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details) values(r.store_id,auth.uid(),'flex_refund_reviewed',jsonb_build_object('order_id',p_order,'previous',r.decision,'decision',p_decision,'reason',btrim(p_note),'invoice_id',invoice_value,'adjustment_cents',difference));
end $decide$;

-- Carry signed differences into a later ordinary Flex invoice on the SAME
-- contract. Applications are immutable and counted once, including reversals
-- of previously applied decisions. Credits that would erase the entire next
-- invoice remain pending for a later cycle; no zero-value invoice is created.
create table pitacco_private.flex_invoice_adjustment_applications(
 source_invoice_id uuid not null references pitacco_private.flex_invoice_review_adjustments(invoice_id),
 target_invoice_id uuid not null references pitacco_private.commercial_invoices(id) deferrable initially deferred,
 contract_id uuid not null references pitacco_private.commercial_contracts(id),
 target_period_end date not null,
 amount_cents bigint not null check(amount_cents<>0),
 applied_at timestamptz not null default now(),
 primary key(source_invoice_id,target_invoice_id),
 check(source_invoice_id<>target_invoice_id)
);
alter table pitacco_private.flex_invoice_adjustment_applications enable row level security;
revoke all on pitacco_private.flex_invoice_adjustment_applications from public,anon,authenticated,service_role;
create index flex_adjustment_target_cycle on pitacco_private.flex_invoice_adjustment_applications(contract_id,target_period_end);
create or replace function pitacco_private.flex_applied_cycle_adjustment(p_contract uuid,p_period_end date)
returns bigint language sql stable security definer set search_path='' as $sum$
 select coalesce(sum(a.amount_cents),0)::bigint from pitacco_private.flex_invoice_adjustment_applications a where a.contract_id=p_contract and a.target_period_end=p_period_end;
$sum$;
revoke all on function pitacco_private.flex_applied_cycle_adjustment(uuid,date) from public,anon,authenticated,service_role;
create or replace function pitacco_private.apply_flex_invoice_adjustments()
returns trigger language plpgsql security definer set search_path='' as $apply$
declare c pitacco_private.commercial_contracts%rowtype; b pitacco_private.commercial_closings%rowtype; rows_value jsonb; delta bigint;
begin
 if new.kind<>'commission' then return new;end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 if exists(select 1 from pitacco_private.commercial_invoices i where i.contract_id=new.contract_id and i.kind=new.kind and i.period_end=new.period_end) then return new;end if;
 select * into c from pitacco_private.commercial_contracts where id=new.contract_id;
 if not found or c.plan_code<>'free' or pitacco_private.flex_commission_legacy_period(c.id,new.period_end) then return new;end if;
 select * into b from pitacco_private.commercial_closings where contract_id=c.id and kind=new.kind and period_end=new.period_end for update;
 if not found or b.state<>'calculated' or b.amount_cents is distinct from new.amount_cents or new.amount_cents<=0 then return new;end if;
 -- Only decisions recorded before this weekly cutoff are eligible.
 with pending as (
 select a.invoice_id,a.delta_cents-coalesce((select sum(x.amount_cents) from pitacco_private.flex_invoice_adjustment_applications x where x.source_invoice_id=a.invoice_id),0) as remaining
 from pitacco_private.flex_invoice_review_adjustments a join pitacco_private.flex_invoice_review_baselines v on v.invoice_id=a.invoice_id
 where v.contract_id=c.id and v.period_end<new.period_end and a.updated_at<new.period_end::timestamp at time zone 'America/Sao_Paulo'
 )
 select coalesce(jsonb_agg(to_jsonb(p) order by p.invoice_id),'[]'::jsonb),coalesce(sum(p.remaining),0) into rows_value,delta from pending p where p.remaining<>0;
 if jsonb_array_length(rows_value)=0 or new.amount_cents+delta<=0 then return new;end if;
 insert into pitacco_private.flex_invoice_adjustment_applications(source_invoice_id,target_invoice_id,contract_id,target_period_end,amount_cents)
 select (v->>'invoice_id')::uuid,new.id,c.id,new.period_end,(v->>'remaining')::bigint from jsonb_array_elements(rows_value) v;
 new.amount_cents:=new.amount_cents+delta;
 update pitacco_private.commercial_closings set amount_cents=new.amount_cents,details=details||jsonb_build_object('flex_adjustment_cents',delta) where contract_id=c.id and kind=new.kind and period_end=new.period_end;
 return new;
end $apply$;
revoke all on function pitacco_private.apply_flex_invoice_adjustments() from public,anon,authenticated,service_role;
create trigger apply_flex_invoice_adjustments before insert on pitacco_private.commercial_invoices for each row execute function pitacco_private.apply_flex_invoice_adjustments();

-- Preserve the applied adjustment during subsequent closing refreshes.
do $patch$
declare d text; a text; b text;
begin
 d:=pg_get_functiondef('pitacco_private.refresh_flex_commission_closings()'::regprocedure);
 a:='round(base::numeric*(c.terms->>''commission_basis_points'')::int/10000)::bigint';
 b:='''base_cents'',base,';
 if strpos(d,a)=0 or strpos(d,b)=0 then raise exception 'Flex carry-forward closing anchor changed';end if;
 d:=replace(d,a,a||'+pitacco_private.flex_applied_cycle_adjustment(c.id,wed)');
 d:=replace(d,b,b||'''flex_adjustment_cents'',pitacco_private.flex_applied_cycle_adjustment(c.id,wed),');
 execute d;
end $patch$;

create or replace function public.pitacco_owner_flex_refund_reviews(p_store uuid default null,p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $list$
declare result jsonb;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_page is null or p_page not between 0 and 100000 then raise exception 'Página inválida' using errcode='22023';end if;
 with rows as (
 select r.*,s.name as store_name,exists(select 1 from pitacco_private.commercial_invoices i where i.contract_id=r.contract_id and i.kind='commission' and i.period_end=r.period_end) as invoice_issued,
 exists(select 1 from pitacco_private.flex_invoice_review_items x where x.order_id=r.order_id) as invoice_reviewable,
 (select a.delta_cents from pitacco_private.flex_invoice_review_adjustments a join pitacco_private.flex_invoice_review_baselines b on b.invoice_id=a.invoice_id where b.contract_id=r.contract_id and b.period_end=r.period_end) as invoice_adjustment_cents,
 (select coalesce(sum(x.amount_cents),0) from pitacco_private.flex_invoice_adjustment_applications x join pitacco_private.flex_invoice_review_baselines b on b.invoice_id=x.source_invoice_id where b.contract_id=r.contract_id and b.period_end=r.period_end) as invoice_applied_cents,
 (select a.delta_cents-coalesce((select sum(x.amount_cents) from pitacco_private.flex_invoice_adjustment_applications x where x.source_invoice_id=a.invoice_id),0) from pitacco_private.flex_invoice_review_adjustments a join pitacco_private.flex_invoice_review_baselines b on b.invoice_id=a.invoice_id where b.contract_id=r.contract_id and b.period_end=r.period_end) as invoice_remaining_cents
 from pitacco_private.flex_local_refund_reviews r join public.stores s on s.id=r.store_id where p_store is null or r.store_id=p_store
 ), page as (select * from rows order by refund_at desc,order_id limit 25 offset p_page*25)
 select jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(page) order by refund_at desc,order_id) from page),'[]'::jsonb),'has_more',(select count(*)>(p_page::bigint+1)*25 from rows)) into result;
 return result;
end $list$;
revoke all on function public.pitacco_owner_flex_refund_reviews(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_flex_refund_reviews(uuid,integer) to authenticated;

-- Issue in chronological order so backlogged cycles cannot consume the
-- available adjustment ahead of an earlier eligible weekly invoice.
do $patch$
declare d text; a text:='on conflict(contract_id,kind,period_end) do nothing';
begin
 d:=pg_get_functiondef('pitacco_private.issue_commercial_invoices()'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Flex invoice issuance anchor changed';end if;
 execute replace(d,a,'order by period_end,contract_id,kind '||a);
end $patch$;

-- Internal descriptive indicators, not a fraud verdict or an automatic
-- commercial decision. Cohort = orders CREATED during the selected period.
-- The numerator contains only reversals actually captured by the review ledger.
create index flex_review_sale_cohort on pitacco_private.flex_local_refund_reviews(sale_at,store_id);
create or replace function public.pitacco_owner_flex_reversal_indicators(p_store uuid default null,p_days integer default 30,p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $indicators$
declare today_br date:=(now() at time zone 'America/Sao_Paulo')::date; start_br date; lo timestamptz; hi timestamptz; result jsonb;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_days is null or p_days not in (7,30,90) or p_page is null or p_page not between 0 and 100000 then raise exception 'Consulta inválida' using errcode='22023';end if;
 start_br:=today_br-p_days+1;
 lo:=start_br::timestamp at time zone 'America/Sao_Paulo';
 hi:=(today_br+1)::timestamp at time zone 'America/Sao_Paulo';
 with cohort as materialized (
  select o.id,o.store_id,c.id as contract_id
  from public.orders o
  cross join lateral (
   select cc.id,cc.plan_code,cc.effective_from,cc.terms
   from pitacco_private.commercial_contracts cc
   where cc.store_id=o.store_id and cc.effective_from<=(o.created_at at time zone 'America/Sao_Paulo')::date
   and (cc.valid_from_at is null or cc.valid_from_at<=o.created_at)
   and (cc.valid_until_at is null or cc.valid_until_at>o.created_at)
   order by cc.effective_from desc,cc.valid_from_at desc nulls last,cc.id limit 1
  ) c
  where o.created_at>=lo and o.created_at<hi and o.created_at<=now()
   and (p_store is null or o.store_id=p_store) and pitacco_private.flex_own_reversal_source(o.source)
   and o.status in ('pending','accepted','cancelled','rejected')
   and coalesce(o.receipt->>'is_test','false')='false' and coalesce(o.receipt->>'test','false')='false' and coalesce(o.receipt->>'ifood_test','false')='false'
   and c.plan_code='free' and (o.created_at at time zone 'America/Sao_Paulo')::date>=c.effective_from+coalesce((c.terms->>'trial_days')::int,0)
 ), totals as (
  select x.store_id,count(*) as order_count,count(r.order_id) as reversal_count,
   count(r.order_id) filter(where r.same_day) as same_day_count,
   count(r.order_id) filter(where not r.same_day) as late_count,
   count(r.order_id) filter(where r.decision='auto_waived') as pending_review_count,
   count(r.order_id) filter(where r.reviewed_at is not null and r.decision='charge') as reviewed_charge_count,
   count(r.order_id) filter(where r.product_cents is null) as unknown_base_count,
   coalesce(sum(r.product_cents),0) as reversed_product_cents,
   coalesce(sum(r.product_cents) filter(where r.decision in ('auto_waived','waived')),0) as waived_product_cents
  from cohort x left join pitacco_private.flex_local_refund_reviews r on r.order_id=x.id and r.store_id=x.store_id and r.contract_id=x.contract_id
  group by x.store_id
 ), rows as materialized (
  select t.*,s.name as store_name,round(100.0*t.reversal_count/nullif(t.order_count,0),2) as reversal_percent,
   (t.reversal_count>=5 and t.reversal_count*100.0>=t.order_count*10.0) or t.late_count>=3 as attention
  from totals t join public.stores s on s.id=t.store_id
 ), page as (
  select * from rows order by attention desc,reversal_percent desc,reversal_count desc,store_id limit 25 offset p_page*25
 )
 select jsonb_build_object('start_date',start_br,'end_date',today_br,'store_count',(select count(*) from rows),
  'attention_count',(select count(*) from rows where attention),'has_more',(select count(*)>(p_page::bigint+1)*25 from rows),
  'rows',coalesce((select jsonb_agg(to_jsonb(page) order by attention desc,reversal_percent desc,reversal_count desc,store_id) from page),'[]'::jsonb))
 into result;
 return result;
end $indicators$;
revoke all on function public.pitacco_owner_flex_reversal_indicators(uuid,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_flex_reversal_indicators(uuid,integer,integer) to authenticated;

-- Partial refund evidence is separate from the existing full-reversal ledger.
-- No merchant-callable writer and no inferred product refund from gross cash.
-- Staging billing uses only verified events. Provider/cashier provenance
-- and mixed full/partial flows still require production validation.
create table pitacco_private.flex_partial_refund_sales(
 order_id uuid primary key references public.orders(id) on delete restrict,
 store_id uuid not null references public.stores(id),
 contract_id uuid not null references pitacco_private.commercial_contracts(id),
 sale_at timestamptz not null,
 original_product_cents bigint not null check(original_product_cents>0),
 original_paid_cents bigint not null check(original_paid_cents>0)
);
create table pitacco_private.flex_partial_refund_events(
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references pitacco_private.flex_partial_refund_sales(order_id) on delete restrict,
 source text not null check(source in ('verified_provider','verified_cashier')),
 event_key text not null check(char_length(event_key) between 1 and 160),
 refund_at timestamptz not null,
 cash_cents bigint not null check(cash_cents>0),
 product_cents bigint check(product_cents>=0 and product_cents<=cash_cents),
 reason text not null check(char_length(reason) between 3 and 500),
 same_day boolean not null,
 decision text not null check(decision in ('auto_waived','waived','charge','unresolved')),
 reviewed_by uuid references auth.users(id),
 reviewed_at timestamptz,
 review_note text,
 recorded_at timestamptz not null default clock_timestamp(),
 unique(source,event_key),
 check(decision not in ('auto_waived','waived') or (same_day and product_cents is not null))
);
alter table pitacco_private.flex_partial_refund_sales enable row level security;
alter table pitacco_private.flex_partial_refund_events enable row level security;
revoke all on pitacco_private.flex_partial_refund_sales,pitacco_private.flex_partial_refund_events from public,anon,authenticated,service_role;
create index flex_partial_refund_event_order on pitacco_private.flex_partial_refund_events(order_id,refund_at);
-- The trusted server calls this only after verifying a real partial refund,
-- its immutable event identity and its product allocation. No client receipt
-- metadata alone is accepted as evidence of payment or refund.
create or replace function pitacco_private.record_verified_flex_partial_refund(p_order uuid,p_source text,p_event_key text,p_refund_at timestamptz,p_cash_cents bigint,p_product_cents bigint,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $record$
declare o public.orders%rowtype; c pitacco_private.commercial_contracts%rowtype; s pitacco_private.flex_partial_refund_sales%rowtype; existing pitacco_private.flex_partial_refund_events%rowtype; day_br date; sale_cents bigint; paid_cents bigint; cash_sum bigint; product_sum bigint; unknown_count bigint; same boolean; result uuid; reason_value text:=btrim(coalesce(p_reason,'')); key_value text:=btrim(coalesce(p_event_key,''));
begin
 if p_order is null or p_source is null or p_source not in ('verified_provider','verified_cashier') or char_length(key_value) not between 1 and 160 or p_refund_at is null or not isfinite(p_refund_at) or p_refund_at>clock_timestamp()
 or p_cash_cents is null or p_cash_cents<=0 or (p_product_cents is not null and (p_product_cents<0 or p_product_cents>p_cash_cents)) or char_length(reason_value) not between 3 and 500 then raise exception 'Evento parcial inválido' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 select * into o from public.orders where id=p_order for update;
 if not found then raise exception 'Pedido indisponível' using errcode='22023';end if;
 select * into existing from pitacco_private.flex_partial_refund_events where source=p_source and event_key=key_value;
 if found then
  if existing.order_id is distinct from p_order or existing.refund_at is distinct from p_refund_at or existing.cash_cents is distinct from p_cash_cents or existing.product_cents is distinct from p_product_cents or existing.reason is distinct from reason_value then raise exception 'Identificador de estorno reutilizado com dados divergentes' using errcode='22023';end if;
  return existing.id;
 end if;
 if not pitacco_private.flex_own_reversal_source(o.source) or p_refund_at<o.created_at or coalesce(o.receipt->>'is_test','false')<>'false' or coalesce(o.receipt->>'test','false')<>'false' or coalesce(o.receipt->>'ifood_test','false')<>'false' then raise exception 'Venda própria não elegível' using errcode='22023';end if;
 if exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=o.id) then raise exception 'Pedido com reversão integral; conciliação específica necessária' using errcode='55000';end if;
 select * into s from pitacco_private.flex_partial_refund_sales where order_id=o.id;
 if not found then
  day_br:=(o.created_at at time zone 'America/Sao_Paulo')::date;
  select * into c from pitacco_private.commercial_contracts cc where cc.store_id=o.store_id and cc.effective_from<=day_br
   and (cc.valid_from_at is null or cc.valid_from_at<=o.created_at) and (cc.valid_until_at is null or cc.valid_until_at>o.created_at)
   order by cc.effective_from desc,cc.valid_from_at desc nulls last,cc.id limit 1;
  if not found or c.plan_code<>'free' or day_br<c.effective_from+coalesce((c.terms->>'trial_days')::int,0) then raise exception 'Venda fora do contrato Flex' using errcode='22023';end if;
  sale_cents:=pitacco_private.commission_product_base_by_source(o.source,o.receipt);
  select round(coalesce(sum(m.amount),0)*100)::bigint into paid_cents from public.store_payment_receipts m where m.order_id=o.id and m.store_id=o.store_id;
  if sale_cents is null or sale_cents<=0 or paid_cents<=0 or o.status<>'accepted' then raise exception 'Base ou recebimento original não identificado' using errcode='55000';end if;
  insert into pitacco_private.flex_partial_refund_sales(order_id,store_id,contract_id,sale_at,original_product_cents,original_paid_cents)
   values(o.id,o.store_id,c.id,o.created_at,sale_cents,paid_cents) returning * into s;
 end if;
 select coalesce(sum(e.cash_cents),0),coalesce(sum(e.product_cents),0),count(*) filter(where e.product_cents is null) into cash_sum,product_sum,unknown_count from pitacco_private.flex_partial_refund_events e where e.order_id=o.id;
 if cash_sum+p_cash_cents>=s.original_paid_cents or product_sum+coalesce(p_product_cents,0)>s.original_product_cents then raise exception 'Limite de estorno parcial atingido; concilie devolução integral separadamente' using errcode='22023';end if;
 -- Conservative bound: unresolved cash may include products. Do not accept
 -- a known allocation that could exceed the original product base.
 if p_product_cents is not null and unknown_count>0 and product_sum+p_product_cents+(select coalesce(sum(e.cash_cents),0) from pitacco_private.flex_partial_refund_events e where e.order_id=o.id and e.product_cents is null)>s.original_product_cents then raise exception 'Alocação anterior indefinida; conciliação necessária' using errcode='55000';end if;
 same:=(s.sale_at at time zone 'America/Sao_Paulo')::date=(p_refund_at at time zone 'America/Sao_Paulo')::date;
 insert into pitacco_private.flex_partial_refund_events(order_id,source,event_key,refund_at,cash_cents,product_cents,reason,same_day,decision)
 values(o.id,p_source,key_value,p_refund_at,p_cash_cents,p_product_cents,reason_value,same,case when p_product_cents is null then 'unresolved' when same then 'auto_waived' else 'charge' end) returning id into result;
 return result;
end $record$;
revoke all on function pitacco_private.record_verified_flex_partial_refund(uuid,text,text,timestamptz,bigint,bigint,text) from public,anon,authenticated,service_role;

create or replace function public.pitacco_owner_flex_partial_refunds(p_store uuid default null,p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $list$
declare result jsonb;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_page is null or p_page not between 0 and 100000 then raise exception 'Página inválida' using errcode='22023';end if;
 with rows as materialized (
  select e.id,e.order_id,s.store_id,st.name as store_name,s.sale_at,e.refund_at,e.cash_cents,e.product_cents,e.reason,e.same_day,e.decision,e.review_note,
   s.original_product_cents,s.original_paid_cents,
   inv.id is not null as invoice_issued,
   exists(select 1 from pitacco_private.flex_partial_invoice_items i where i.event_id=e.id and i.invoice_id=inv.id) as invoice_reviewable,
   (select a.delta_cents-coalesce((select sum(x.amount_cents) from pitacco_private.flex_invoice_adjustment_applications x where x.source_invoice_id=a.invoice_id),0) from pitacco_private.flex_invoice_review_adjustments a where a.invoice_id=inv.id) as invoice_remaining_cents,
   exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=s.order_id) as mixed_reversal,
   case when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=s.order_id) then null else
   s.original_product_cents-coalesce((select sum(x.product_cents) from pitacco_private.flex_partial_refund_events x where x.order_id=s.order_id and x.same_day and x.decision in ('auto_waived','waived')),0) end as candidate_product_base_cents
  from pitacco_private.flex_partial_refund_events e join pitacco_private.flex_partial_refund_sales s on s.order_id=e.order_id join public.stores st on st.id=s.store_id
  left join pitacco_private.commercial_invoices inv on inv.contract_id=s.contract_id and inv.kind='commission'
   and inv.period_end=(s.sale_at at time zone 'America/Sao_Paulo')::date-((extract(isodow from (s.sale_at at time zone 'America/Sao_Paulo')::date)::int-3+7)%7)+7
  where p_store is null or s.store_id=p_store
 ), page as (select * from rows order by refund_at desc,id limit 25 offset p_page*25)
 select jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(page) order by refund_at desc,id) from page),'[]'::jsonb),'has_more',(select count(*)>(p_page::bigint+1)*25 from rows)) into result;
 return result;
end $list$;
create or replace function public.pitacco_owner_decide_flex_partial_refund(p_event uuid,p_decision text,p_note text)
returns void language plpgsql security definer set search_path='' as $decide$
declare e pitacco_private.flex_partial_refund_events%rowtype; s pitacco_private.flex_partial_refund_sales%rowtype; invoice_value uuid; cycle_end date; difference bigint;
begin
 if auth.uid() is null or not coalesce(public.pitacco_is_platform_owner(),false) or coalesce(auth.jwt()->>'aal','')<>'aal2' then raise exception 'Sem permissão ou segundo fator' using errcode='42501';end if;
 if p_decision is null or p_decision not in ('waived','charge') or char_length(btrim(coalesce(p_note,''))) not between 3 and 500 then raise exception 'Decisão inválida' using errcode='22023';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('pitacco-commercial-closing-v1',0));
 select * into e from pitacco_private.flex_partial_refund_events where id=p_event for update;
 if not found then raise exception 'Estorno parcial indisponível' using errcode='22023';end if;
 select * into s from pitacco_private.flex_partial_refund_sales where order_id=e.order_id;
 if p_decision='waived' and (not e.same_day or e.product_cents is null) then raise exception 'Abatimento não elegível' using errcode='22023';end if;
 if exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=e.order_id) then raise exception 'Reversões mistas exigem conciliação específica' using errcode='55000';end if;
 cycle_end:=(s.sale_at at time zone 'America/Sao_Paulo')::date;
 cycle_end:=cycle_end-((extract(isodow from cycle_end)::int-3+7)%7)+7;
 select i.id into invoice_value from pitacco_private.commercial_invoices i where i.contract_id=s.contract_id and i.kind='commission' and i.period_end=cycle_end for update;
 if invoice_value is not null and not exists(select 1 from pitacco_private.flex_partial_invoice_items x where x.event_id=p_event and x.invoice_id=invoice_value) then raise exception 'Evento sem snapshot da fatura; conciliação manual necessária' using errcode='55000';end if;
 if e.decision=p_decision and e.review_note is not distinct from btrim(p_note) then return;end if;
 update pitacco_private.flex_partial_refund_events set decision=p_decision,review_note=btrim(p_note),reviewed_by=auth.uid(),reviewed_at=clock_timestamp() where id=p_event;
 if invoice_value is not null then difference:=pitacco_private.recalculate_flex_review_delta(invoice_value,auth.uid());end if;
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details) values(s.store_id,auth.uid(),'flex_partial_refund_reviewed',jsonb_build_object('order_id',s.order_id,'event_id',p_event,'previous',e.decision,'decision',p_decision,'reason',btrim(p_note),'invoice_id',invoice_value,'adjustment_cents',difference));
end $decide$;
revoke all on function public.pitacco_owner_flex_partial_refunds(uuid,integer),public.pitacco_owner_decide_flex_partial_refund(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_flex_partial_refunds(uuid,integer),public.pitacco_owner_decide_flex_partial_refund(uuid,text,text) to authenticated;

-- Verified partial events can affect only the original own-order cycle.
-- An issued invoice freezes the exact event decisions used at issuance.
create table pitacco_private.flex_partial_invoice_items(
 event_id uuid primary key references pitacco_private.flex_partial_refund_events(id),
 invoice_id uuid not null references pitacco_private.flex_invoice_review_baselines(invoice_id),
 original_waived_cents bigint not null check(original_waived_cents>=0)
);
alter table pitacco_private.flex_partial_invoice_items enable row level security;
revoke all on pitacco_private.flex_partial_invoice_items from public,anon,authenticated,service_role;
create index flex_partial_invoice_items_invoice on pitacco_private.flex_partial_invoice_items(invoice_id);

create or replace function pitacco_private.flex_partial_order_base(p_order uuid,p_contract uuid,p_period_end date)
returns bigint language sql stable security definer set search_path='' as $base$
 select s.original_product_cents-coalesce((
  select sum(case when inv.id is not null then coalesce(i.original_waived_cents,0)
                  when e.same_day and e.decision in ('auto_waived','waived') then coalesce(e.product_cents,0)
                  else 0 end)
  from pitacco_private.flex_partial_refund_events e
  left join pitacco_private.flex_partial_invoice_items i on i.event_id=e.id and i.invoice_id=inv.id
  where e.order_id=s.order_id
 ),0)::bigint
 from pitacco_private.flex_partial_refund_sales s
 left join pitacco_private.commercial_invoices inv on inv.contract_id=s.contract_id and inv.kind='commission' and inv.period_end=p_period_end
 where s.order_id=p_order and s.contract_id=p_contract
 and (s.sale_at at time zone 'America/Sao_Paulo')::date>=p_period_end-7
 and (s.sale_at at time zone 'America/Sao_Paulo')::date<p_period_end;
$base$;
revoke all on function pitacco_private.flex_partial_order_base(uuid,uuid,date) from public,anon,authenticated,service_role;

create or replace function pitacco_private.flex_reviewed_local_base(p_order uuid,p_source text,p_receipt jsonb,p_contract uuid,p_period_end date)
returns bigint language sql stable security definer set search_path='' as $base$
 select case
 when pitacco_private.flex_own_reversal_source(p_source) and exists(select 1 from pitacco_private.flex_partial_refund_sales s where s.order_id=p_order and s.contract_id=p_contract)
 then case when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order) then null
 else pitacco_private.flex_partial_order_base(p_order,p_contract,p_period_end) end
 when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order and r.contract_id=p_contract and r.period_end=p_period_end and r.same_day and pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision) in ('auto_waived','waived')) then 0
 when exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order and r.contract_id=p_contract and r.period_end=p_period_end and r.tab_id is not null)
 then (select r.product_cents from pitacco_private.flex_local_refund_reviews r where r.order_id=p_order and r.contract_id=p_contract and r.period_end=p_period_end and r.tab_id is not null)
 else pitacco_private.commission_product_base_by_source(p_source,p_receipt) end;
$base$;
-- Generic full reversals bypass the normal order scan. Mixed events must
-- instead hold the cycle for reconciliation, not double-apply abatements.
do $patch$
declare d text; a text; b text; fn regprocedure;
begin
 foreach fn in array array['pitacco_private.refresh_flex_commission_closings()'::regprocedure,'pitacco_private.commercial_amount_calculate(uuid,date)'::regprocedure] loop
  d:=pg_get_functiondef(fn);
  a:='sum(r.product_cents) filter(where pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge'')';
  b:='count(*) filter(where pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge'' and r.product_cents is null)';
  if strpos(d,a)=0 or strpos(d,b)=0 then raise exception 'Partial mixed reversal anchor changed';end if;
  d:=replace(d,a,'sum(r.product_cents) filter(where pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge'' and not exists(select 1 from pitacco_private.flex_partial_refund_sales ps where ps.order_id=r.order_id))');
  d:=replace(d,b,'count(*) filter(where (pitacco_private.flex_invoice_effective_decision(r.order_id,r.decision)=''charge'' and r.product_cents is null) or exists(select 1 from pitacco_private.flex_partial_refund_sales ps where ps.order_id=r.order_id))');
  execute d;
 end loop;
end $patch$;

create or replace function pitacco_private.capture_flex_partial_invoice_items()
returns trigger language plpgsql security definer set search_path='' as $capture$
declare b pitacco_private.commercial_closings%rowtype; c pitacco_private.commercial_contracts%rowtype;
begin
 if new.kind<>'commission' or not exists(select 1 from pitacco_private.flex_invoice_review_baselines v where v.invoice_id=new.id) then return new;end if;
 select * into b from pitacco_private.commercial_closings where contract_id=new.contract_id and kind=new.kind and period_end=new.period_end;
 select * into c from pitacco_private.commercial_contracts where id=new.contract_id;
 insert into pitacco_private.flex_partial_invoice_items(event_id,invoice_id,original_waived_cents)
 select e.id,new.id,case when e.same_day and e.decision in ('auto_waived','waived') then coalesce(e.product_cents,0) else 0 end
 from pitacco_private.flex_partial_refund_events e join pitacco_private.flex_partial_refund_sales s on s.order_id=e.order_id
 join public.orders o on o.id=s.order_id and o.store_id=s.store_id
 where s.contract_id=new.contract_id
 and s.sale_at>=greatest(b.period_start::timestamp at time zone 'America/Sao_Paulo',c.valid_from_at)
 and s.sale_at<least(new.period_end::timestamp at time zone 'America/Sao_Paulo',coalesce(c.valid_until_at,'infinity'::timestamptz))
 and pitacco_private.flex_own_reversal_source(o.source) and o.status='accepted'
 and coalesce(o.receipt->>'is_test','false')='false' and coalesce(o.receipt->>'test','false')='false' and coalesce(o.receipt->>'ifood_test','false')='false'
 and (o.preparation_status='completed' or exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status='entregue'))
 and not exists(select 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.status='cancelada')
 and not exists(select 1 from pitacco_private.flex_local_refund_reviews r where r.order_id=o.id);
 return new;
end $capture$;
revoke all on function pitacco_private.capture_flex_partial_invoice_items() from public,anon,authenticated,service_role;
-- Alphabetical trigger order: after the original invoice baseline is captured.
create trigger z_capture_flex_partial_invoice_items after insert on pitacco_private.commercial_invoices for each row execute function pitacco_private.capture_flex_partial_invoice_items();

-- Both review RPCs must recompute ONE combined delta per source invoice.
create or replace function pitacco_private.recalculate_flex_review_delta(p_invoice uuid,p_actor uuid)
returns bigint language plpgsql security definer set search_path='' as $delta$
declare v pitacco_private.flex_invoice_review_baselines%rowtype; full_delta bigint; partial_delta bigint; difference bigint;
begin
 select * into v from pitacco_private.flex_invoice_review_baselines where invoice_id=p_invoice;
 if not found then raise exception 'Fatura sem base original' using errcode='55000';end if;
 if exists(select 1 from pitacco_private.flex_partial_invoice_items i join pitacco_private.flex_partial_refund_events e on e.id=i.event_id join pitacco_private.flex_local_refund_reviews r on r.order_id=e.order_id where i.invoice_id=p_invoice)
 or exists(select 1 from pitacco_private.flex_invoice_review_items i join pitacco_private.flex_partial_refund_sales s on s.order_id=i.order_id where i.invoice_id=p_invoice)
 then raise exception 'Fatura com reversões mistas; conciliação específica necessária' using errcode='55000';end if;
 select coalesce(sum(i.product_cents*(case when r.decision='charge' then 1 else 0 end-case when i.original_decision='charge' then 1 else 0 end)),0)
 into full_delta from pitacco_private.flex_invoice_review_items i join pitacco_private.flex_local_refund_reviews r on r.order_id=i.order_id where i.invoice_id=p_invoice;
 select coalesce(sum(i.original_waived_cents-case when e.same_day and e.decision in ('auto_waived','waived') then coalesce(e.product_cents,0) else 0 end),0)
 into partial_delta from pitacco_private.flex_partial_invoice_items i join pitacco_private.flex_partial_refund_events e on e.id=i.event_id where i.invoice_id=p_invoice;
 if v.base_cents+full_delta+partial_delta<0 then raise exception 'Ajuste supera base original' using errcode='55000';end if;
 difference:=round((v.base_cents+full_delta+partial_delta)::numeric*v.rate_bps/10000)::bigint-v.invoice_cents;
 insert into pitacco_private.flex_invoice_review_adjustments(invoice_id,delta_cents,state,updated_by)
 values(p_invoice,difference,case when difference=0 then 'no_difference' else 'pending_reconciliation' end,p_actor)
 on conflict(invoice_id) do update set delta_cents=excluded.delta_cents,state=excluded.state,updated_by=excluded.updated_by,updated_at=clock_timestamp();
 return difference;
end $delta$;
revoke all on function pitacco_private.recalculate_flex_review_delta(uuid,uuid) from public,anon,authenticated,service_role;

-- Source adapter for the existing cashier refund workflow: operate on the
-- committed settlement and its recorded payment receipts, never on a client
-- supplied timestamp or a request to reduce Flex commission.
-- Cashier confirmation remains a declaration of a real external refund,
-- NOT independent proof from a payment provider.
create or replace function pitacco_private.local_refund_original_base(p_order uuid,p_store uuid,p_tab uuid)
returns bigint language sql stable security definer set search_path='' as $base$
 select case
 when o.receipt->>'local_service_base_total' ~ '^[0-9]{1,10}([.][0-9]{1,2})?$'
 and pitacco_private.commission_product_base_by_source(o.source,o.receipt) is not null
 then least(round((o.receipt->>'local_service_base_total')::numeric*100)::bigint,
 pitacco_private.commission_product_base_by_source(o.source,o.receipt))
 else null end
 from public.orders o join pitacco_private.local_service_tab_orders l on l.order_id=o.id and l.store_id=o.store_id
 join pitacco_private.local_service_settlements s on s.tab_id=l.tab_id and s.store_id=l.store_id
 where o.id=p_order and o.store_id=p_store and l.tab_id=p_tab
 and pitacco_private.flex_own_reversal_source(o.source)
 and o.status='accepted' and o.receipt->>'local_service_closed'='true'
 and exists(select 1 from public.manual_payments m where m.order_id=o.id and m.store_id=o.store_id)
 and exists(select 1 from public.store_payment_receipts m where m.order_id=o.id and m.store_id=o.store_id);
$base$;
revoke all on function pitacco_private.local_refund_original_base(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Financial reversals must not create inventory receipts. In particular a
-- financial refund cannot unlock physical return of prepared food or open
-- drinks. Existing physical-return RPC continues to require its own evidence.
-- Guard the full local reversal against duplicate financial outflows when
-- a verified partial event already exists for a linked order.
create or replace function pitacco_private.guard_local_refund_after_partial()
returns trigger language plpgsql security definer set search_path='' as $guard$
begin
 if exists(select 1 from pitacco_private.local_service_tab_orders l
  join pitacco_private.flex_partial_refund_sales s on s.order_id=l.order_id and s.store_id=l.store_id
  join pitacco_private.flex_partial_refund_events e on e.order_id=s.order_id
  where l.tab_id=new.tab_id and l.store_id=new.store_id) then
  raise exception 'Comanda com devolução parcial registrada; concilie apenas o saldo restante antes de novo estorno' using errcode='55000';
 end if;
 return new;
end $guard$;
revoke all on function pitacco_private.guard_local_refund_after_partial() from public,anon,authenticated,service_role;
create trigger guard_local_refund_after_partial before insert on pitacco_private.local_service_refunds for each row execute function pitacco_private.guard_local_refund_after_partial();

-- Cash-basis breakdown of closed tabs, not extra revenue. Read the immutable
-- settlement snapshots rather than multiplying rows through the order join.
create or replace function public.pitacco_local_service_financial_breakdown(p_store uuid,p_start date,p_end date)
returns jsonb language plpgsql stable security definer set search_path='' as $report$
declare result jsonb; lower_bound timestamptz; upper_bound timestamptz;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) or p_end<p_start or p_end-p_start>366 then raise exception 'Informe um período válido de até 367 dias' using errcode='22023';end if;
 lower_bound:=p_start::timestamp at time zone 'America/Sao_Paulo';
 upper_bound:=(p_end+1)::timestamp at time zone 'America/Sao_Paulo';
 with settled as (
  select s.amount,coalesce(s.base_amount,s.amount) as base,s.service_amount,
   s.amount-coalesce(s.base_amount,s.amount)-s.service_amount as adjustment
  from pitacco_private.local_service_settlements s
  join pitacco_private.local_service_tabs t on t.id=s.tab_id and t.store_id=s.store_id
  where s.store_id=p_store and t.status='closed' and s.confirmed_at>=lower_bound and s.confirmed_at<upper_bound
 )
 select jsonb_build_object('closed_count',count(*),'base_amount',coalesce(sum(base),0),
 'service_amount',coalesce(sum(service_amount),0),'service_count',count(*) filter(where service_amount>0),
 'payment_increase',coalesce(sum(greatest(adjustment,0)),0),'increase_count',count(*) filter(where adjustment>0),
 'payment_discount',coalesce(sum(greatest(-adjustment,0)),0),'discount_count',count(*) filter(where adjustment<0),
 'received_amount',coalesce(sum(amount),0)) into result from settled;
 -- Refunds are cash outflows on their own confirmation date, not a rewrite
 -- of the historical receipt. Net can be negative on refund-only days.
 return result||(select jsonb_build_object('refund_count',count(*),'refund_amount',coalesce(sum(r.amount),0),
 'net_received_amount',(result->>'received_amount')::numeric-coalesce(sum(r.amount),0))
 from pitacco_private.local_service_refunds r where r.store_id=p_store and r.confirmed_at>=lower_bound and r.confirmed_at<upper_bound);
end $report$;
revoke all on function public.pitacco_local_service_financial_breakdown(uuid,date,date) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_local_service_financial_breakdown(uuid,date,date) to authenticated;
create index local_service_settlement_financial_period on pitacco_private.local_service_settlements(store_id,confirmed_at);

notify pgrst,'reload schema';
commit;
