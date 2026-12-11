-- Upgrade installed sandbox queue, after the auto-accept upgrade.
-- Official reason IDs and Portuguese labels transcribed from the 99Food developer portal, Cancelar Pedido, screenshot supplied by operator on 2026-12-11.
-- No provider calls, no pilot activation, no change to other order sources.
begin;
alter table pitacco_private.food99_preparation_requests drop constraint food99_preparation_requests_action_check;
alter table pitacco_private.food99_preparation_requests add check(action in ('confirm','ready','cancel'));
create table pitacco_private.food99_cancel_reason_catalog(
 reason_id integer primary key check(reason_id in (1010,1020,1030,1040,1050,1060,1070,1071,1072,1073,1074,1080)),
 label text not null check(length(trim(label)) between 1 and 200),
 source_reference text not null check(length(trim(source_reference))>0),
 own_delivery_only boolean not null check(own_delivery_only=(reason_id in (1060,1071,1072))),
 enabled boolean not null default false
);
insert into pitacco_private.food99_cancel_reason_catalog(reason_id,label,source_reference,own_delivery_only,enabled)
select id,label,'99Food developer portal / Cancelar Pedido / Lista reason_id (2026-12-11)',id in (1060,1071,1072),true
from (values
 (1010,'Item esgotado'),
 (1020,'Loja fechada hoje.'),
 (1030,'A loja está muito ocupada para preparar o pedido.'),
 (1040,'Acidente grave ou interrupção de serviços públicos'),
 (1050,'Cancelado devido a problema do cliente.'),
 (1060,'Nenhum serviço de entrega disponível'),
 (1070,'O menu precisa ser atualizado.'),
 (1071,'O pedido está fora da área de entrega.'),
 (1072,'O endereço de entrega está em uma área insegura.'),
 (1073,'Suspeita de fraude ou pegadinha'),
 (1074,'Dúvidas sobre taxas ou promoções'),
 (1080,'Outro motivo')
) v(id,label);
alter table pitacco_private.food99_cancel_reason_catalog enable row level security;
revoke all on pitacco_private.food99_cancel_reason_catalog from public,anon,authenticated,service_role;
alter table pitacco_private.food99_preparation_requests add column cancel_reason_id integer references pitacco_private.food99_cancel_reason_catalog(reason_id);
alter table pitacco_private.food99_preparation_requests add column cancel_reason text;
alter table pitacco_private.food99_preparation_requests add check(
 (action='cancel' and actor_id is not null and cancel_reason_id is not null
 and (cancel_reason is null or length(trim(cancel_reason)) between 1 and 200)
 and (cancel_reason_id<>1080 or cancel_reason is not null))
 or (action<>'cancel' and cancel_reason_id is null and cancel_reason is null));
alter table pitacco_private.food99_action_journal drop constraint food99_action_journal_action_check;
alter table pitacco_private.food99_action_journal add check(action in ('confirm','ready','verify_code','cancel'));
do $constraints$
declare n text;
begin
 select conname into strict n from pg_constraint where conrelid='pitacco_private.food99_action_journal'::regclass
 and contype='c' and pg_get_constraintdef(oid) like '%expected_status%' and pg_get_constraintdef(oid) like '%verify_code%' and pg_get_constraintdef(oid) like '%confirm%';
 execute format('alter table pitacco_private.food99_action_journal drop constraint %I',n);
end $constraints$;
alter table pitacco_private.food99_action_journal add check(
 (action='confirm' and expected_status=100) or (action='ready' and expected_status=200)
 or (action='verify_code' and expected_status in (400,500))
 or (action='cancel' and expected_status in (100,200,400,500) and actor_id is not null));
alter table pitacco_private.food99_cancellation_proofs alter column inbox_id drop not null;
alter table pitacco_private.food99_cancellation_proofs add column journal_id uuid unique references pitacco_private.food99_action_journal(id);
alter table pitacco_private.food99_cancellation_proofs add check((inbox_id is null)<>(journal_id is null));

create or replace function public.pitacco_99food_cancel_reasons(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $reasons$
declare o public.orders%rowtype;
begin
 select * into o from public.orders where id=p_order;
 if not found or auth.uid() is null or not public.is_store_manager(o.store_id)
 or o.source is distinct from '99food' or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb
 or o.receipt->'is_test' is distinct from 'true'::jsonb or o.receipt->'test' is distinct from 'true'::jsonb
 or o.receipt->>'environment' is distinct from 'sandbox' or o.receipt->>'logistics' is distinct from 'loja'
 or not exists(select 1 from pitacco_private.food99_preparation_pilots where store_id=o.store_id and enabled)
 then raise exception 'Pedido indisponível' using errcode='42501';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',reason_id,'label',label,'requires_description',reason_id=1080) order by reason_id)
 from pitacco_private.food99_cancel_reason_catalog where enabled and (not own_delivery_only or o.receipt->>'logistics'='loja')),'[]'::jsonb);
end $reasons$;
revoke all on function public.pitacco_99food_cancel_reasons(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99food_cancel_reasons(uuid) to authenticated;

create or replace function public.pitacco_99food_request_cancel(p_order uuid,p_reason_id integer,p_reason text default null)
returns jsonb language plpgsql security definer set search_path='' as $request$
declare o public.orders%rowtype; a uuid:=auth.uid(); r pitacco_private.food99_preparation_requests%rowtype;
begin
 if a is null or p_reason_id is null or (p_reason is not null and length(trim(p_reason))>200)
 or (p_reason_id=1080 and nullif(trim(p_reason),'') is null)
 then raise exception 'Informe o motivo do cancelamento' using errcode='22023';end if;
 select * into o from public.orders where id=p_order for update;
 if not found or not public.is_store_manager(o.store_id) then raise exception 'Pedido indisponível' using errcode='42501';end if;
 if o.source is distinct from '99food' or o.receipt->'is_test' is distinct from 'true'::jsonb
 or o.receipt->'test' is distinct from 'true'::jsonb or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb
 or o.receipt->>'environment' is distinct from 'sandbox' or o.receipt->>'logistics' is distinct from 'loja'
 or o.request_id is null or coalesce(o.receipt->>'external_order_id','') !~ '^[1-9][0-9]{0,18}$'
 or not exists(select 1 from pitacco_private.food99_preparation_pilots where store_id=o.store_id and enabled)
 or pitacco_private.control_store_order_gate(o.store_id)->>'orders_blocked' is distinct from 'false'
 or pitacco_private.control_store_order_gate(o.store_id)->>'plan_access' is distinct from 'ready'
 then raise exception 'Ações 99Food ainda não liberadas para este pedido' using errcode='42501';end if;
 if not exists(select 1 from pitacco_private.food99_cancel_reason_catalog c where c.reason_id=p_reason_id and c.enabled and (not c.own_delivery_only or o.receipt->>'logistics'='loja'))
 then raise exception 'Motivo 99Food não disponível' using errcode='22023';end if;
 select * into r from pitacco_private.food99_preparation_requests where order_id=o.id and action='cancel';
 if found then
  if r.cancel_reason_id is distinct from p_reason_id or r.cancel_reason is distinct from nullif(trim(p_reason),'') then raise exception 'Cancelamento já solicitado com outro motivo';end if;
  return jsonb_build_object('status',r.state);end if;
 if not coalesce((o.status='pending' and o.preparation_status='preparing' and o.receipt->'provider_status'='100'::jsonb)
 or (o.status='accepted' and o.preparation_status='preparing' and o.receipt->'provider_status'='200'::jsonb)
 or (o.status='accepted' and o.preparation_status='ready' and o.receipt->'provider_status' in ('400'::jsonb,'500'::jsonb)),false)
 then raise exception 'Pedido não está na etapa esperada';end if;
 if exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=o.id and j.state not in ('committed','invalid_code'))
 or exists(select 1 from pitacco_private.food99_preparation_requests q where q.order_id=o.id and q.state in ('queued','claimed','review'))
 then raise exception 'Já existe uma ação pendente. Confira antes de cancelar';end if;
 insert into pitacco_private.food99_preparation_requests(store_id,order_id,actor_id,action,cancel_reason_id,cancel_reason)
 values(o.store_id,o.id,a,'cancel',p_reason_id,nullif(trim(p_reason),'')) returning * into r;
 return jsonb_build_object('status',r.state);
end $request$;
revoke all on function public.pitacco_99food_request_cancel(uuid,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99food_request_cancel(uuid,integer,text) to authenticated;

do $upgrade$
declare d text; a text;
begin
 d:=pg_get_functiondef('pitacco_private.food99_reserve_action(uuid,uuid,uuid,text,uuid,text,integer)'::regprocedure);
 a:='p_action not in (''confirm'',''ready'',''verify_code'')';
 if strpos(d,a)=0 then raise exception 'RESERVE_ACTION_ANCHOR';end if;
 d:=replace(d,a,'p_action not in (''confirm'',''ready'',''verify_code'',''cancel'')');
 a:='or (p_action=''verify_code'' and p_expected in (400,500) and o.status=''accepted'' and o.preparation_status=''ready''))';
 if strpos(d,a)=0 then raise exception 'RESERVE_STATE_ANCHOR';end if;
 execute replace(d,a,substring(a from 1 for length(a)-1)||' or (p_action=''cancel'' and p_actor is not null and ((p_expected=100 and o.status=''pending'' and o.preparation_status=''preparing'') or (p_expected=200 and o.status=''accepted'' and o.preparation_status=''preparing'') or (p_expected in (400,500) and o.status=''accepted'' and o.preparation_status=''ready''))))');
 d:=pg_get_functiondef('pitacco_private.food99_claim_preparation(uuid)'::regprocedure);
 a:='''action'',req.action';
 if strpos(d,a)=0 then raise exception 'CLAIM_REASON_ANCHOR';end if;
 execute replace(d,a,a||',''cancel_reason_id'',req.cancel_reason_id,''cancel_reason'',req.cancel_reason');
 d:=pg_get_functiondef('pitacco_private.food99_enqueue_automatic(uuid)'::regprocedure);
 a:='q.order_id=p.id and q.action=''confirm''';
 if strpos(d,a)=0 then raise exception 'AUTO_CANCEL_QUEUE_ANCHOR';end if;
 execute replace(d,a,'q.order_id=p.id and (q.action=''confirm'' or (q.action=''cancel'' and q.state in (''queued'',''claimed'',''review'')))');
 d:=pg_get_functiondef('public.pitacco_99food_request_preparation(uuid,text)'::regprocedure);
 a:='select * into req from pitacco_private.food99_preparation_requests where order_id=o.id and action=p_action;';
 if strpos(d,a)=0 then raise exception 'MANUAL_CANCEL_QUEUE_ANCHOR';end if;
 execute replace(d,a,'if exists(select 1 from pitacco_private.food99_preparation_requests q where q.order_id=o.id and q.action=''cancel'' and q.state in (''queued'',''claimed'',''review'')) then raise exception ''Cancelamento pendente. Confira antes de prosseguir'';end if;'||chr(10)||a);
end $upgrade$;
create or replace function pitacco_private.food99_apply_cancellation_evidence(
 p_store uuid,p_order uuid,p_request uuid,p_external text,p_inbox bigint,p_expected integer,p_status integer,p_journal uuid
) returns jsonb language plpgsql security invoker set search_path='' as $cancel$
declare o public.orders%rowtype; collected_ids uuid[];
begin
 if ((p_inbox is null)=(p_journal is null)) or (p_inbox is not null and p_inbox<=0) or p_expected is null or p_expected not in (100,200,400,500)
 or p_status is null or p_status not in (901,902,903,921,922,923,941,942,943,944,945,946,961,971,981)
 then return jsonb_build_object('status','review');end if;
 select * into o from public.orders where id=p_order and store_id=p_store for update;
 if not found or o.source is distinct from '99food' or o.request_id is distinct from p_request
 or o.receipt->>'external_order_id' is distinct from p_external or o.receipt->>'logistics' is distinct from 'loja'
 or o.receipt->'is_test' is distinct from 'true'::jsonb or o.receipt->'test' is distinct from 'true'::jsonb
 or o.receipt->'provider_sandbox' is distinct from 'true'::jsonb or o.receipt->>'environment' is distinct from 'sandbox'
 then return jsonb_build_object('status','review');end if;
 if p_journal is not null and not exists(select 1 from pitacco_private.food99_action_journal j
 where j.id=p_journal and j.order_id=o.id and j.store_id=o.store_id and j.request_id=p_request
 and j.provider_order_id=p_external and j.action='cancel' and j.actor_id is not null
 and j.expected_status=p_expected and j.state='api_acknowledged' and j.provider_errno=0 and j.acknowledged_at is not null)
 then return jsonb_build_object('status','review');end if;
 if exists(select 1 from pitacco_private.food99_cancellation_proofs p where p.order_id=o.id and p.store_id=p_store
 and p.provider_order_id=p_external and p.provider_status=p_status) and o.status='cancelled'
 then return jsonb_build_object('status','duplicate');end if;
 if o.status not in ('pending','accepted') or o.preparation_status='completed'
 or o.receipt->'provider_status' is distinct from to_jsonb(p_expected)
 or exists(select 1 from pitacco_private.food99_action_journal j where j.order_id=o.id and j.state not in ('committed','invalid_code') and j.id is distinct from p_journal)
 then return jsonb_build_object('status','review');end if;
 perform 1 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id order by d.id for update;
 if exists(select 1 from public.deliveries d where d.order_id=o.id and
 (d.store_id is distinct from o.store_id or d.source is distinct from '99food' or d.logistics_provider is distinct from 'loja'
 or d.status='entregue' or d.delivery_code_verified_at is not null
 or (d.collected_at is not null and not exists(select 1 from public.couriers c where c.id=d.courier_id and c.store_id=d.store_id and c.fleet_type='propria'))))
 then return jsonb_build_object('status','review');end if;
 select coalesce(array_agg(d.id),'{}'::uuid[]) into collected_ids
 from public.deliveries d where d.order_id=o.id and d.store_id=o.store_id and d.collected_at is not null;
 insert into pitacco_private.food99_cancellation_proofs(order_id,store_id,inbox_id,provider_order_id,provider_status,journal_id)
 values(o.id,o.store_id,p_inbox,p_external,p_status,p_journal);
 -- The existing order cancellation, own return and push triggers handle the
 -- physical package. Ensure their effects are present before committing.
 update public.orders set status='cancelled',
 receipt=receipt||jsonb_build_object('provider_status',p_status,'provider_cancel_confirmed_at',clock_timestamp(),'provider_refund_review_required',true)
 where id=o.id;
 update public.deliveries set status='cancelada',updated_at=clock_timestamp()
 where order_id=o.id and store_id=o.store_id and status not in ('entregue','cancelada');
 if exists(select 1 from unnest(collected_ids) x(id) where not exists(
 select 1 from pitacco_private.own_delivery_returns r where r.delivery_id=x.id and r.order_id=o.id and r.store_id=o.store_id
 and r.reason='customer_cancelled' and r.state in ('returning','at_store','received')))
 then raise exception '99FOOD_RETURN_NOT_PRESERVED';end if;
 insert into public.operation_audit(store_id,order_id,action,details)
 values(o.store_id,o.id,'99food_sandbox_cancel_confirmed',jsonb_build_object('inbox_id',p_inbox,'journal_id',p_journal,'provider_status',p_status,'refund_review_required',true));
 return jsonb_build_object('status','cancelled');
end $cancel$;


revoke all on function pitacco_private.food99_apply_cancellation_evidence(uuid,uuid,uuid,text,bigint,integer,integer,uuid) from public,anon,authenticated,service_role;
create or replace function pitacco_private.food99_apply_cancellation(
 p_store uuid,p_order uuid,p_request uuid,p_external text,p_inbox bigint,p_expected integer,p_status integer
) returns jsonb language sql security invoker set search_path='' as $existing$
 select pitacco_private.food99_apply_cancellation_evidence(p_store,p_order,p_request,p_external,p_inbox,p_expected,p_status,null)
$existing$;
create or replace function pitacco_private.food99_commit_merchant_cancel(p_id uuid,p_status integer)
returns boolean language plpgsql security invoker set search_path='' as $commit$
declare j pitacco_private.food99_action_journal%rowtype; r jsonb;
begin
 select * into j from pitacco_private.food99_action_journal where id=p_id and action='cancel' and state='api_acknowledged';
 if not found then return false;end if;
 r:=pitacco_private.food99_apply_cancellation_evidence(j.store_id,j.order_id,j.request_id,j.provider_order_id,null,j.expected_status,p_status,j.id);
 if r->>'status'<>'cancelled' then return false;end if;
 update pitacco_private.food99_action_journal set state='committed',provider_status=p_status,committed_at=clock_timestamp()
 where id=p_id and state='api_acknowledged';
 if not found then raise exception '99FOOD_CANCEL_JOURNAL_CHANGED';end if;
 return true;
end $commit$;
revoke all on function pitacco_private.food99_commit_merchant_cancel(uuid,integer) from public,anon,authenticated,service_role;
notify pgrst,'reload schema';
commit;
