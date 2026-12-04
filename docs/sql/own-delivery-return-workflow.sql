-- Staged own-courier returns. Install only on a disposable database first.
-- No stock credit, payout, wage deduction or payment/refund mutation.
begin;
create table if not exists pitacco_private.own_delivery_returns(
 delivery_id uuid primary key references public.deliveries(id) on delete restrict,
 store_id uuid not null references public.stores(id),
 order_id uuid not null references public.orders(id),
 courier_id uuid not null references public.couriers(id),
 reason text not null check(reason in ('customer_missing','customer_cancelled','damaged')),
 state text not null default 'requested' check(state in ('requested','returning','at_store','received')),
 items jsonb not null check(jsonb_typeof(items)='array'),
 requested_by uuid, requested_at timestamptz not null default clock_timestamp(),
 approved_by uuid, approved_at timestamptz, arrived_at timestamptz,
 received_by uuid, received_at timestamptz, inspection jsonb,
 damage_review_pending boolean not null default false
);
alter table pitacco_private.own_delivery_returns enable row level security;
revoke all on pitacco_private.own_delivery_returns from public,anon,authenticated,service_role;
create table if not exists pitacco_private.own_return_damage_decisions(
 delivery_id uuid primary key references pitacco_private.own_delivery_returns(delivery_id) on delete restrict,
 decision text not null check(decision in ('waived','approved_pending_posting')),
 loss_cents bigint not null check(loss_cents between 0 and 100000000),
 debit_cents bigint not null check(debit_cents between 0 and loss_cents),
 actor uuid not null, decided_at timestamptz not null default clock_timestamp(),
 justification text not null check(length(justification) between 5 and 500),
 evidence_hash text check(evidence_hash ~ '^[0-9a-f]{64}$'),
 legal_basis text check(legal_basis in ('agreement_and_proven_fault','proven_intent','lawful_independent_contract')),
 check((decision='waived' and debit_cents=0) or (decision='approved_pending_posting' and debit_cents>0 and evidence_hash is not null and legal_basis is not null))
);
alter table pitacco_private.own_return_damage_decisions enable row level security;
revoke all on pitacco_private.own_return_damage_decisions from public,anon,authenticated,service_role;
create or replace function pitacco_private.own_return_items(p_receipt jsonb)
returns jsonb language plpgsql immutable set search_path='' as $f$
declare x jsonb;n integer:=0;j jsonb:='[]';
begin
 if jsonb_typeof(p_receipt->'items') is distinct from 'array' then return '[]';end if;
 if jsonb_array_length(p_receipt->'items')>100 then return '[]';end if;
 for x in select value from jsonb_array_elements(p_receipt->'items') loop
  n:=n+1;
  if jsonb_typeof(x->'name') is distinct from 'string' or coalesce(x->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then return '[]';end if;
  j:=j||jsonb_build_array(jsonb_build_object('line',n,'name',left(x->>'name',150),'quantity',(x->>'quantity')::integer,'finished_product_id',case when coalesce(x->>'product_id','') ~ '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$' and not (x ?| array['variant_id','combo_id','combo_items','pizza','flavors']) and (not (x ? 'modifiers') or x->'modifiers'='[]'::jsonb) then x->>'product_id' end));
 end loop;
 return j;
end $f$;
revoke all on function pitacco_private.own_return_items(jsonb) from public,anon,authenticated,service_role;
create or replace function pitacco_private.own_return_inspection(p_items jsonb,p_inspection jsonb)
returns boolean language plpgsql immutable set search_path='' as $f$
declare x jsonb;y jsonb;n bigint;damage boolean:=false;
begin
 if jsonb_typeof(p_items) is distinct from 'array' or jsonb_typeof(p_inspection) is distinct from 'array' then raise exception 'Conferência obrigatória' using errcode='22023';end if;
 if jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)<>jsonb_array_length(p_inspection) then raise exception 'Confira todos os itens' using errcode='22023';end if;
 for x in select value from jsonb_array_elements(p_items) loop
  select count(*),min(value::text)::jsonb into n,y from jsonb_array_elements(p_inspection) where value->>'line'=x->>'line';
  if n<>1 or jsonb_typeof(y) is distinct from 'object' or coalesce(y->>'eligible','') !~ '^[0-9]{1,3}$' or coalesce(y->>'quarantine','') !~ '^[0-9]{1,3}$' or coalesce(y->>'damaged','') !~ '^[0-9]{1,3}$' or coalesce(y->>'missing','') !~ '^[0-9]{1,3}$' then raise exception 'Quantidades inválidas' using errcode='22023';end if;
  if (y->>'eligible')::integer+(y->>'quarantine')::integer+(y->>'damaged')::integer+(y->>'missing')::integer<>(x->>'quantity')::integer or ((y->>'eligible')::integer>0 and y->'safety_checked' is distinct from 'true'::jsonb) then raise exception 'Confira quantidade e segurança sanitária' using errcode='22023';end if;
  damage:=damage or (y->>'damaged')::integer>0 or (y->>'missing')::integer>0;
 end loop;
 return damage;
end $f$;
revoke all on function pitacco_private.own_return_inspection(jsonb,jsonb) from public,anon,authenticated,service_role;
create or replace function public.pitacco_own_return_action(p_delivery uuid,p_action text,p_reason text default null,p_inspection jsonb default null)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare d public.deliveries%rowtype;o public.orders%rowtype;r pitacco_private.own_delivery_returns%rowtype;a uuid:=auth.uid();manager boolean;driver boolean;damage boolean;
begin
 if a is null then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into d from public.deliveries where id=p_delivery;
 if not found or d.order_id is null then raise exception 'Entrega indisponível' using errcode='42501';end if;
 select * into o from public.orders where id=d.order_id and store_id=d.store_id for update;
 if not found then raise exception 'Pedido indisponível' using errcode='42501';end if;
 select * into d from public.deliveries where id=p_delivery and order_id=o.id and store_id=o.store_id for update;
 if not found or d.logistics_provider<>'loja' or not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria') then raise exception 'Apenas frota própria' using errcode='42501';end if;
 manager:=coalesce(public.is_store_manager(d.store_id),false);
 driver:=coalesce(public.pitacco_courier_session_ready(),false) and exists(select 1 from public.couriers c where c.id=d.courier_id and c.user_id=a and c.active);
 if not(manager or driver) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into r from pitacco_private.own_delivery_returns where delivery_id=d.id for update;
 if p_action='request' then
  if r.delivery_id is not null then return jsonb_build_object('state',r.state,'balance_changed',false);end if;
  if d.collected_at is null or d.delivery_code_verified_at is not null or d.status not in ('aceita','retirada','cancelada') or p_reason is null or p_reason not in ('customer_missing','customer_cancelled','damaged') then raise exception 'Retorno indisponível' using errcode='55000';end if;
  if p_reason='customer_missing' and (d.status<>'retirada' or d.arrived_at is null) then raise exception 'Registre a chegada ao cliente';end if;
  if p_reason='customer_cancelled' and o.status<>'cancelled' then raise exception 'Aguarde confirmação do cancelamento';end if;
  insert into pitacco_private.own_delivery_returns(delivery_id,store_id,order_id,courier_id,reason,requested_by,items) values(d.id,d.store_id,d.order_id,d.courier_id,p_reason,a,pitacco_private.own_return_items(o.receipt)) returning * into r;
 elsif r.delivery_id is null or r.courier_id<>d.courier_id then raise exception 'Retorno indisponível' using errcode='42501';
 elsif p_action='approve' and manager then
  if r.state='requested' then update pitacco_private.own_delivery_returns set state='returning',approved_by=a,approved_at=clock_timestamp() where delivery_id=d.id returning * into r;
  elsif r.state<>'returning' then raise exception 'Retorno já avançou';end if;
 elsif p_action='arrive' and driver then
  if r.state='returning' then
   if exists(select 1 from public.deliveries x where x.courier_id=d.courier_id and x.id<>d.id and x.collected_at is not null and x.status not in ('entregue','cancelada') and not exists(select 1 from pitacco_private.own_delivery_returns other_return where other_return.delivery_id=x.id and other_return.state in ('returning','at_store','received'))) then raise exception 'Conclua os demais pedidos já coletados antes de registrar o retorno' using errcode='55000';end if;
   update pitacco_private.own_delivery_returns set state='at_store',arrived_at=clock_timestamp() where delivery_id=d.id returning * into r;
  elsif r.state<>'at_store' then raise exception 'Retorno não autorizado';end if;
 elsif p_action='receive' and manager then
  if r.state='received' then
   if r.inspection is distinct from p_inspection then raise exception 'Conferência já registrada';end if;
   return jsonb_build_object('state',r.state,'damage_review_pending',r.damage_review_pending,'balance_changed',false);
  end if;
  if r.state<>'at_store' then raise exception 'Aguarde retorno físico';end if;
  damage:=pitacco_private.own_return_inspection(r.items,p_inspection);
  update pitacco_private.own_delivery_returns set state='received',received_by=a,received_at=clock_timestamp(),inspection=p_inspection,damage_review_pending=damage where delivery_id=d.id returning * into r;
 else raise exception 'Ação não autorizada' using errcode='42501';end if;
 insert into public.operation_audit(store_id,order_id,actor,action,details) values(d.store_id,d.order_id,a,'own_return_'||p_action,jsonb_build_object('delivery',d.id,'state',r.state,'reason',r.reason));
 return jsonb_build_object('state',r.state,'damage_review_pending',r.damage_review_pending,'balance_changed',false);
end $f$;
revoke all on function public.pitacco_own_return_action(uuid,text,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_action(uuid,text,text,jsonb) to authenticated;
-- An explicit manager decision records an intention only. Pending review is
-- absence of a decision. Actual posting must be bound to the canonical payout
-- ledger, lawful basis, available payable balance and reversible audit.
create or replace function public.pitacco_own_return_damage_decide(p_delivery uuid,p_decision text,p_loss_cents bigint,p_debit_cents bigint,p_justification text,p_exclusive_fault boolean default false,p_driver_heard boolean default false,p_legal_basis text default null,p_evidence_hash text default null)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare r pitacco_private.own_delivery_returns%rowtype;v pitacco_private.own_return_damage_decisions%rowtype;a uuid:=auth.uid();j text:=btrim(coalesce(p_justification,''));
begin
 select * into r from pitacco_private.own_delivery_returns where delivery_id=p_delivery for update;
 if a is null or not found or not coalesce(public.is_store_manager(r.store_id),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if r.state<>'received' or not r.damage_review_pending then raise exception 'Não há dano apurado para revisão' using errcode='55000';end if;
 if p_decision is null or p_decision not in ('waived','approved_pending_posting') or p_loss_cents is null or p_loss_cents not between 0 and 100000000 or p_debit_cents is null or p_debit_cents not between 0 and p_loss_cents or length(j) not between 5 and 500 then raise exception 'Decisão inválida' using errcode='22023';end if;
 if p_decision='waived' and p_debit_cents<>0 then raise exception 'Sem desconto exige valor zero' using errcode='22023';end if;
 if p_decision='approved_pending_posting' and (p_debit_cents<=0 or p_exclusive_fault is distinct from true or p_driver_heard is distinct from true or p_legal_basis is null or p_legal_basis not in ('agreement_and_proven_fault','proven_intent','lawful_independent_contract') or p_evidence_hash is null or p_evidence_hash !~ '^[0-9a-f]{64}$') then raise exception 'Comprove responsabilidade exclusiva, manifestação e base legal' using errcode='22023';end if;
 select * into v from pitacco_private.own_return_damage_decisions where delivery_id=r.delivery_id;
 if found then
  if v.decision is distinct from p_decision or v.loss_cents is distinct from p_loss_cents or v.debit_cents is distinct from p_debit_cents or v.justification is distinct from j or v.legal_basis is distinct from p_legal_basis or v.evidence_hash is distinct from p_evidence_hash then raise exception 'Decisão já registrada; revisão auditada necessária' using errcode='55000';end if;
 else
  insert into pitacco_private.own_return_damage_decisions(delivery_id,decision,loss_cents,debit_cents,actor,justification,evidence_hash,legal_basis) values(r.delivery_id,p_decision,p_loss_cents,p_debit_cents,a,j,p_evidence_hash,p_legal_basis) returning * into v;
  insert into public.operation_audit(store_id,order_id,actor,action,details) values(r.store_id,r.order_id,a,'own_return_damage_decision',jsonb_build_object('delivery',r.delivery_id,'decision',v.decision,'loss_cents',v.loss_cents,'debit_cents',v.debit_cents,'posted',false));
 end if;
 return jsonb_build_object('decision',v.decision,'debit_cents',v.debit_cents,'posted',false,'balance_changed',false);
end $f$;
revoke all on function public.pitacco_own_return_damage_decide(uuid,text,bigint,bigint,text,boolean,boolean,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_damage_decide(uuid,text,bigint,bigint,text,boolean,boolean,text,text) to authenticated;
-- The legacy cancellation removes a delivery from the active queue. Preserve
-- physical return in a separate ledger only if a collected package is still out.
create or replace function pitacco_private.own_return_on_cancel()
returns trigger language plpgsql security definer set search_path='' as $f$
begin
 if new.status='cancelada' and old.status is distinct from new.status and old.status<>'entregue' and new.logistics_provider='loja' and new.collected_at is not null and new.delivery_code_verified_at is null and new.order_id is not null and exists(select 1 from public.couriers c where c.id=new.courier_id and c.store_id=new.store_id and c.fleet_type='propria') then
  insert into pitacco_private.own_delivery_returns(delivery_id,store_id,order_id,courier_id,reason,state,approved_at,items)
  select new.id,new.store_id,o.id,new.courier_id,'customer_cancelled','returning',clock_timestamp(),pitacco_private.own_return_items(o.receipt) from public.orders o where o.id=new.order_id and o.store_id=new.store_id and o.status='cancelled'
  on conflict(delivery_id) do update set state='returning',approved_at=clock_timestamp() where own_delivery_returns.state='requested';
 end if;return new;
end $f$;
revoke all on function pitacco_private.own_return_on_cancel() from public,anon,authenticated,service_role;
drop trigger if exists own_return_on_cancel on public.deliveries;
create trigger own_return_on_cancel after update of status on public.deliveries for each row execute function pitacco_private.own_return_on_cancel();
-- Hold original dispatch until a separately reviewed resolution is implemented.
create or replace function pitacco_private.own_return_hold()
returns trigger language plpgsql security definer set search_path='' as $f$
begin
 if exists(select 1 from pitacco_private.own_delivery_returns r where r.order_id=new.order_id and r.store_id=new.store_id) then
  if tg_op='INSERT' then raise exception 'Pedido em devolução: aguarde resolução' using errcode='55000';end if;
  if new.courier_id is distinct from old.courier_id or new.batch_id is distinct from old.batch_id or new.logistics_provider is distinct from old.logistics_provider or (new.status is distinct from old.status and new.status<>'cancelada') then raise exception 'Pedido em devolução: aguarde resolução' using errcode='55000';end if;
 end if;
 return new;
end $f$;
revoke all on function pitacco_private.own_return_hold() from public,anon,authenticated,service_role;
drop trigger if exists own_return_hold on public.deliveries;
create trigger own_return_hold before insert or update of status,courier_id,batch_id,logistics_provider on public.deliveries for each row execute function pitacco_private.own_return_hold();
create or replace function public.pitacco_own_return_list(p_store uuid default null)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_store is not null and not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_store is null and not coalesce(public.pitacco_courier_session_ready(),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return coalesce((select jsonb_agg(j order by stamp desc) from (
 select jsonb_build_object('delivery_id',r.delivery_id,'order_id',r.order_id,'courier_name',case when p_store is not null then c.name end,'customer_name',case when p_store is not null then o.receipt->>'customer' end,'requested_at',r.requested_at,'state',r.state,'reason',r.reason,'store_name',s.name,'latitude',s.latitude,'longitude',s.longitude,'public_number',public.pitacco_order_public_label(o.receipt,o.source),'items',case when p_store is not null then r.items end,'inspection',case when p_store is not null then r.inspection end,'damage_review_pending',r.damage_review_pending,'decision',v.decision,'debit_cents',v.debit_cents,'posted',false) j,r.requested_at stamp
 from pitacco_private.own_delivery_returns r join public.stores s on s.id=r.store_id join public.orders o on o.id=r.order_id and o.store_id=r.store_id join public.couriers c on c.id=r.courier_id left join pitacco_private.own_return_damage_decisions v on v.delivery_id=r.delivery_id
 where (p_store is not null and r.store_id=p_store) or (p_store is null and c.user_id=auth.uid() and c.active and c.store_id=r.store_id and c.fleet_type='propria' and (r.state<>'received' or exists(select 1 from public.deliveries d where d.id=r.delivery_id and d.status not in ('entregue','cancelada'))))
 order by (r.state='received'),r.requested_at desc limit 100
 )q),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_own_return_list(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_list(uuid) to authenticated;
-- One atomic receipt and optional damage decision. Posting is enabled only with the separate finance SQL.
create or replace function public.pitacco_own_return_confirm(p_delivery uuid,p_inspection jsonb,p_decision text,p_loss_cents bigint default null,p_debit_cents bigint default 0,p_justification text default null,p_exclusive_fault boolean default false,p_driver_heard boolean default false,p_legal_basis text default null,p_evidence_reference text default null)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare j jsonb;v jsonb;h text;posting jsonb:='{"posted":false}';
begin
 if p_decision is null or p_decision not in ('waived','pending','approved_pending_posting') then raise exception 'Selecione uma decisão' using errcode='22023';end if;
 j:=public.pitacco_own_return_action(p_delivery,'receive',null,p_inspection);
 if j->>'damage_review_pending'='true' and p_decision<>'pending' then
  if p_decision='approved_pending_posting' then
   if length(btrim(coalesce(p_evidence_reference,''))) not between 5 and 200 then raise exception 'Informe referência da apuração' using errcode='22023';end if;
   h:=encode(sha256(convert_to(btrim(p_evidence_reference),'UTF8')),'hex');
   v:=public.pitacco_own_return_damage_decide(p_delivery,p_decision,p_loss_cents,p_debit_cents,p_justification,p_exclusive_fault,p_driver_heard,p_legal_basis,h);
   if to_regprocedure('public.pitacco_own_return_post_damage(uuid)') is not null then posting:=public.pitacco_own_return_post_damage(p_delivery);end if;
  else
   v:=public.pitacco_own_return_damage_decide(p_delivery,'waived',0,0,'Loja optou por não descontar; perda não quantificada.');
  end if;
 elsif p_decision='approved_pending_posting' then raise exception 'Não há dano para desconto' using errcode='22023';
 end if;
 return j||jsonb_build_object('decision',coalesce(v->>'decision',case when j->>'damage_review_pending'='true' then 'pending' else 'not_applicable' end),'posted',false)||posting;
end $f$;
revoke all on function public.pitacco_own_return_confirm(uuid,jsonb,text,bigint,bigint,text,boolean,boolean,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_own_return_confirm(uuid,jsonb,text,bigint,bigint,text,boolean,boolean,text,text) to authenticated;
commit;
