-- Issue #336: review-stage core, NOT a production migration.
-- Run only in an isolated database. Public RPC/UI and provider reconciliation
-- are intentionally not wired until the entire payment lifecycle is validated.
begin;
do $isolation$
begin
 if current_database() <> 'pitacco_fixo_homolog' then
   raise exception 'Database must be pitacco_fixo_homolog (isolated)';
 end if;
 if exists(select 1 from public.stores) or exists(select 1 from auth.users) then
   raise exception 'Rehearsal requires an empty synthetic database';
 end if;
end
$isolation$;

create table pitacco_private.fixo_activation_expirations (
 invoice_id uuid primary key references pitacco_private.commercial_invoices(id),
 contract_id uuid not null unique references pitacco_private.commercial_contracts(id),
 store_id uuid not null references public.stores(id),
 request_id uuid references pitacco_private.plan_change_requests(id),
 expired_at timestamptz not null,
 actor_id uuid,
 origin text not null check(origin in ('manual','automatic')),
 check((origin='automatic' and actor_id is null) or (origin='manual' and actor_id is not null)),
 reason text not null check (length(btrim(reason)) between 5 and 500)
);
alter table pitacco_private.fixo_activation_expirations enable row level security;
revoke all on pitacco_private.fixo_activation_expirations from public,anon,authenticated,service_role;

-- Keep eligibility independent of the legacy grace_until (sometimes equal to due_at).
-- NULLs and ambiguous financial state fail closed.
create function pitacco_private.fixo_expiration_eligible(
 p_now timestamptz,p_first_due timestamptz,p_invoice_due timestamptz,
 p_activated timestamptz,p_paid_until timestamptz,p_has_financial_activity boolean
) returns boolean language sql immutable security invoker set search_path='' as $f$
 select coalesce(p_now >= greatest(p_first_due,p_invoice_due)+interval '48 hours'
   and p_first_due is not null and p_invoice_due is not null
   and p_activated is null and p_paid_until is null
   and p_has_financial_activity is false,false)
$f$;
revoke all on function pitacco_private.fixo_expiration_eligible(timestamptz,timestamptz,timestamptz,timestamptz,timestamptz,boolean) from public,anon,authenticated,service_role;

-- Serialize new reservations/claims against the invoice lock used by expiry.
-- A reservation without provider ID is STILL financial activity.
-- These guards are rehearsal-only until late-payment incident handling is integrated.
create function pitacco_private.guard_expired_fixo_invoice()
returns trigger language plpgsql security invoker set search_path='' as $f$
begin
 perform 1 from pitacco_private.commercial_invoices i where i.id=new.invoice_id for update;
 if exists(select 1 from pitacco_private.fixo_activation_expirations e where e.invoice_id=new.invoice_id) then
   raise exception 'Cobrança de ativação expirada; encaminhe eventual pagamento para conciliação' using errcode='23514';
 end if;
 return new;
end
$f$;
revoke all on function pitacco_private.guard_expired_fixo_invoice() from public,anon,authenticated,service_role;
create trigger guard_expired_fixo_invoice before insert or update of invoice_id on pitacco_private.asaas_commercial_charges
 for each row execute function pitacco_private.guard_expired_fixo_invoice();
create trigger guard_expired_fixo_invoice before insert or update of invoice_id on pitacco_private.commercial_payment_claims
 for each row execute function pitacco_private.guard_expired_fixo_invoice();
create trigger guard_expired_fixo_invoice before insert or update of invoice_id on pitacco_private.commercial_manual_payments
 for each row execute function pitacco_private.guard_expired_fixo_invoice();

-- Core state transition for the narrow case of an unused activation invoice.
-- No provider request, no forgiveness of a paid/used plan, no deletion or payment.
-- This is private and not yet called by production plan-selection RPCs.
create function pitacco_private.expire_unissued_fixo_activation_internal(
 p_store uuid,p_contract uuid,p_reason text,p_automatic boolean
) returns uuid language plpgsql security invoker set search_path='' as $f$
declare
 actor uuid:=case when p_automatic then null else auth.uid() end;
 c pitacco_private.commercial_contracts%rowtype;
 f pitacco_private.fixo_prepaid_state%rowtype;
 i pitacco_private.commercial_invoices%rowtype;
 existing uuid;
 ts timestamptz;
 n bigint;
 activity boolean;
 fk record;
 linked boolean;
begin
 if p_automatic is null or (not p_automatic and (actor is null or not (public.pitacco_is_platform_owner() or public.is_store_manager(p_store)))) then
   raise exception 'Sem permissão' using errcode='42501';
 end if;
 if length(btrim(coalesce(p_reason,''))) not between 5 and 500 then
   raise exception 'Justificativa inválida' using errcode='22023';
 end if;
 -- All callers must use READ COMMITTED, as does PostgREST by default.
 if current_setting('transaction_isolation') <> 'read committed' then
   raise exception 'Isolamento não suportado para expiração';
 end if;
 perform 1 from public.stores s where s.id=p_store for update;
 if not found then raise exception 'Loja indisponível'; end if;
 select * into c from pitacco_private.commercial_contracts
 where id=p_contract and store_id=p_store and plan_code='complete' for update;
 if not found then raise exception 'Contrato indisponível'; end if;
 select e.invoice_id into existing from pitacco_private.fixo_activation_expirations e
 where e.contract_id=c.id and e.store_id=p_store;
 if found then return existing; end if;
 if c.valid_until_at is not null then raise exception 'Contrato já encerrado ou programado'; end if;
 select count(*) into n from pitacco_private.commercial_invoices where contract_id=c.id;
 if n<>1 then raise exception 'Histórico de cobranças requer conciliação'; end if;
 select * into i from pitacco_private.commercial_invoices where contract_id=c.id and kind='monthly' for update;
 if not found then raise exception 'Fatura de ativação indisponível'; end if;
 select * into f from pitacco_private.fixo_prepaid_state where contract_id=c.id for update;
 if not found then raise exception 'Estado pré-pago indisponível'; end if;
 if f.previous_flex_contract is not null or exists(select 1 from pitacco_private.commercial_contracts cc where cc.store_id=p_store and cc.id<>c.id and not exists(select 1 from pitacco_private.fixo_activation_expirations ex where ex.contract_id=cc.id)) then raise exception 'Outro contrato exige conciliação';end if;
 if f.first_trial_grace and exists(select 1 from pitacco_private.subscription_admin_controls a where a.store_id=p_store and a.trial_extension_until+interval '48 hours'>now()) then raise exception 'Prazo de teste ainda vigente';end if;
 if f.request_id is not null then
   perform 1 from pitacco_private.plan_change_requests r where r.id=f.request_id and r.store_id=p_store for update;
   if not found then raise exception 'Solicitação divergente'; end if;
 end if;
 -- Fail closed for ANY existing financial linkage, even rejected claims or an
 -- Asaas reservation without payment_id; those need provider-aware reconciliation.
 activity:=false;
 -- Inspect every FK that references the invoice, including overlays deployed
 -- only on some environments. Unknown compound FKs require reconciliation.
 for fk in
   select con.conrelid::regclass as rel, a.attname as col,
     cardinality(con.conkey) as arity, ref.attname as ref_col
   from pg_constraint con
   join pg_attribute a on a.attrelid=con.conrelid and a.attnum=con.conkey[1]
   join pg_attribute ref on ref.attrelid=con.confrelid and ref.attnum=con.confkey[1]
   where con.contype='f' and con.confrelid='pitacco_private.commercial_invoices'::regclass
 loop
   if fk.arity<>1 or fk.ref_col<>'id' then activity:=true;exit;end if;
   execute format('select exists(select 1 from %s where %I=$1)',fk.rel,fk.col)
     into linked using i.id;
   if linked then activity:=true;exit;end if;
 end loop;
 ts:=now();
 if not pitacco_private.fixo_expiration_eligible(ts,f.first_due_at,i.due_at,f.activated_at,f.paid_until,activity) then
   raise exception 'Cobrança não elegível; concilie ou aguarde o vencimento mais 48h';
 end if;
 insert into pitacco_private.fixo_activation_expirations(invoice_id,contract_id,store_id,request_id,expired_at,actor_id,origin,reason)
 values(i.id,c.id,p_store,f.request_id,ts,actor,case when p_automatic then 'automatic' else 'manual' end,btrim(p_reason));
 update pitacco_private.commercial_contracts set valid_until_at=ts where id=c.id;
 update pitacco_private.plan_change_requests set status='cancelled',updated_at=now(),decided_by=actor,decision_note='Ativação não paga expirada após 48 horas.' where id=f.request_id and store_id=p_store and status in ('pending','in_review');
 -- System provenance is recorded in the immutable expiration ledger; never fabricate a human actor.
 if actor is not null then
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details)
 values(p_store,actor,'fixo_activation_expired',jsonb_build_object('invoice_id',i.id,'contract_id',c.id,'request_id',f.request_id,'expired_at',ts,'reason',btrim(p_reason)));
 end if;
 return i.id;
end
$f$;
revoke all on function pitacco_private.expire_unissued_fixo_activation_internal(uuid,uuid,text,boolean) from public,anon,authenticated,service_role;
create function pitacco_private.expire_unissued_fixo_activation(p_store uuid,p_contract uuid,p_reason text)
returns uuid language sql security invoker set search_path='' as $f$
 select pitacco_private.expire_unissued_fixo_activation_internal(p_store,p_contract,p_reason,false)
$f$;
revoke all on function pitacco_private.expire_unissued_fixo_activation(uuid,uuid,text) from public,anon,authenticated,service_role;


-- Existing cancellation guards still reject every normal prepaid cancellation.
-- Only the exact, already recorded expiration authorizes closing its request.
create or replace function pitacco_private.guard_prepaid_request_cancel()
returns trigger language plpgsql set search_path='' as $f$
begin
 if new.status in ('cancelled','declined') and old.status is distinct from new.status and exists(
 select 1 from pitacco_private.fixo_prepaid_state s where s.request_id=old.id
 ) and not (new.status='cancelled' and exists(
 select 1 from pitacco_private.fixo_activation_expirations e
 where e.request_id=old.id and e.store_id=old.store_id
 )) then raise exception 'Existe uma fatura de migração. Solicite a conciliação antes de cancelar.';end if;
 return new;
end
$f$;
create or replace function pitacco_private.guard_prepaid_plan_request()
returns trigger language plpgsql set search_path='' as $f$
begin
 if new.status in ('cancelled','declined') and old.status in ('pending','in_review')
 and exists(select 1 from pitacco_private.fixo_prepaid_state fp where fp.request_id=old.id)
 and not (new.status='cancelled' and exists(
 select 1 from pitacco_private.fixo_activation_expirations e
 where e.request_id=old.id and e.store_id=old.store_id
 )) then raise exception 'A cobrança de migração já foi emitida. Solicite conciliação ao suporte antes de cancelar.';end if;
 return new;
end
$f$;


-- Bounded automatic expiry for unissued activations only.
-- A reservation, provider payment, proof, other contract or uncertain state is
-- never silently cancelled. Failures are surfaced as reconciliation counts.
create function pitacco_private.expire_unissued_fixo_batch(p_limit integer default 50)
returns jsonb language plpgsql security invoker set search_path='' as $f$
declare candidate record; expired integer:=0; deferred integer:=0;
begin
 if p_limit is null or p_limit not between 1 and 100 then raise exception 'Limite inválido';end if;
 if not pg_try_advisory_xact_lock(hashtextextended('pitacco-fixo-expiry-v1',0)) then
  return jsonb_build_object('expired',0,'deferred',0,'busy',true);
 end if;
 for candidate in
  select c.id,c.store_id from pitacco_private.commercial_contracts c
  join pitacco_private.fixo_prepaid_state fp on fp.contract_id=c.id
  where c.plan_code='complete' and c.valid_until_at is null
  and fp.activated_at is null and fp.paid_until is null and fp.previous_flex_contract is null
  and fp.first_due_at+interval '48 hours'<=now()
  and not exists(select 1 from pitacco_private.commercial_contracts cc where cc.store_id=c.store_id and cc.id<>c.id
      and not exists(select 1 from pitacco_private.fixo_activation_expirations ex where ex.contract_id=cc.id))
  -- Exclude known blocked financial rows so a long reconciliation queue cannot
  -- starve the remaining unissued candidates.
  and not exists(select 1 from pitacco_private.commercial_invoices i where i.contract_id=c.id and (
    exists(select 1 from pitacco_private.asaas_commercial_charges a where a.invoice_id=i.id)
    or exists(select 1 from pitacco_private.commercial_manual_payments m where m.invoice_id=i.id)
    or exists(select 1 from pitacco_private.commercial_payment_claims p where p.invoice_id=i.id)))
  order by fp.first_due_at,c.id limit p_limit
 loop
  begin
   perform pitacco_private.expire_unissued_fixo_activation_internal(candidate.store_id,candidate.id,
     'Expiração automática de cobrança de ativação não paga após 48 horas',true);
   expired:=expired+1;
  exception when raise_exception or lock_not_available or deadlock_detected or serialization_failure then
   deferred:=deferred+1;
  end;
 end loop;
 return jsonb_build_object('expired',expired,'deferred',deferred,'busy',false);
end
$f$;
revoke all on function pitacco_private.expire_unissued_fixo_batch(integer) from public,anon,authenticated,service_role;

-- Keep all original transition guards except that a verifiably expired,
-- never-activated contract no longer counts as a competing contract.
do $patch$
declare d text; anchor text:='if exists(select 1 from pitacco_private.commercial_contracts c where c.store_id=r.store_id) and';
begin
 select pg_get_functiondef('pitacco_private.schedule_requested_contract(uuid,date,text)'::regprocedure) into d;
 if (length(d)-length(replace(d,anchor,'')))/length(anchor)<>1 then
  raise exception 'Contract scheduling anchor changed; reconcile deployed source';
 end if;
 execute replace(d,anchor,'if exists(select 1 from pitacco_private.commercial_contracts c where c.store_id=r.store_id and not exists(select 1 from pitacco_private.fixo_activation_expirations ex where ex.contract_id=c.id and ex.store_id=c.store_id)) and');
end
$patch$;

-- Private rehearsal endpoint: actor must be an actual store manager or
-- platform owner. A single transaction expires the unused activation,
-- cancels its pending request and calls the existing contract scheduler.
-- This does not expose any new RPC or change existing paid-contract flows.
create function pitacco_private.reselect_after_unissued_fixo_expiration(
 p_store uuid,p_contract uuid,p_plan text,p_revision text,p_reason text
) returns uuid language plpgsql security invoker set search_path='' as $f$
declare
 actor uuid:=auth.uid();
 req uuid; old_req uuid; result uuid; offer jsonb;
 today date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
 if actor is null or not (public.pitacco_is_platform_owner() or public.is_store_manager(p_store)) then
  raise exception 'Sem permissão' using errcode='42501';
 end if;
 if p_plan is null or p_plan not in ('free','complete') then raise exception 'Plano inválido';end if;
 perform 1 from public.pitacco_plan_catalog_signal where singleton
 and pitacco_private.flex_effective_catalog_revision(today)=p_revision for share;
 if not found then raise exception 'Os termos foram atualizados';end if;
 select x into offer from pitacco_private.plan_catalog_versions v
 cross join lateral jsonb_array_elements(v.plans) x
 where v.revision=p_revision and x->>'code'=p_plan and coalesce((x->>'available')::boolean,true);
 if offer is null then raise exception 'Plano indisponível';end if;
 if p_plan='free' and ((offer->>'monthly_cents')::int is distinct from 0
   or (offer->>'trial_days')::int is distinct from 0
   or offer->>'commission_scope' is distinct from 'all_sales'
   or coalesce((offer->>'commission_basis_points')::int,0) not between 1 and 10000)
 then raise exception 'Condições Flex divergentes';end if;
 perform 1 from public.stores where id=p_store for update;
 if not found then raise exception 'Loja indisponível';end if;
 if exists(select 1 from pitacco_private.commercial_contracts c
   where c.store_id=p_store and c.id<>p_contract
   and not exists(select 1 from pitacco_private.fixo_activation_expirations e where e.contract_id=c.id))
 then raise exception 'Outro contrato existente requer conciliação';end if;
 if exists(select 1 from pitacco_private.fixo_prepaid_state fp where fp.contract_id=p_contract and fp.previous_flex_contract is not null)
 then raise exception 'Preserve o Flex anterior; fluxo requer conciliação';end if;
 perform pitacco_private.expire_unissued_fixo_activation(p_store,p_contract,p_reason);
 select e.request_id into old_req from pitacco_private.fixo_activation_expirations e
 where e.contract_id=p_contract and e.store_id=p_store;
 update pitacco_private.plan_change_requests set status='cancelled',updated_at=now(),decided_by=actor,
  decision_note='Ativação não paga expirada após 48 horas.'
 where id=old_req and store_id=p_store and status in ('pending','in_review');
 if exists(select 1 from pitacco_private.plan_change_requests where store_id=p_store and status in ('pending','in_review'))
 then raise exception 'Outra solicitação pendente';end if;
 -- Admin and manager follow the same validated snapshot. Existing scheduler
 -- performs its own authorization and preserves its established audit trail.
 insert into pitacco_private.plan_change_requests(store_id,requested_by,requested_plan,terms_version)
 values(p_store,actor,p_plan,p_revision) returning id into req;
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details)
 values(p_store,actor,'plan_change_requested',jsonb_build_object('request_id',req,'plan',p_plan,'terms',p_revision,'previous_contract',p_contract));
 result:=pitacco_private.schedule_requested_contract(req,today,p_reason);
 if p_plan='free' then
  update pitacco_private.commercial_contracts set valid_from_at=now() where id=result;
 else
  if not exists(select 1 from pitacco_private.fixo_prepaid_state f
   join pitacco_private.commercial_contracts c on c.id=f.contract_id
   where c.id=result and f.activated_at is null and f.paid_until is null
   and (c.terms->>'trial_days')::int=0)
  then raise exception 'Nova contratação Fixo não pode conceder teste';end if;
 end if;
 return result;
end
$f$;
revoke all on function pitacco_private.reselect_after_unissued_fixo_expiration(uuid,uuid,text,text,text) from public,anon,authenticated,service_role;


-- Public interface for the rehearsal only. All authorization is enforced by
-- the backend, and the mutation rechecks eligibility under the invoice lock.
create function public.pitacco_fixo_reselection_options(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare
 c uuid; inv uuid; n bigint; eligible boolean; activity boolean:=false;
 d timestamptz; f record; fk record; linked boolean; rev text;
begin
 if auth.uid() is null or not (public.pitacco_is_platform_owner() or public.is_store_manager(p_store)) then
  raise exception 'Sem permissão' using errcode='42501';
 end if;
 select count(*) into n from pitacco_private.commercial_contracts cc
 join pitacco_private.fixo_prepaid_state fp on fp.contract_id=cc.id
 where cc.store_id=p_store and cc.plan_code='complete' and cc.valid_until_at is null
 and fp.activated_at is null and fp.paid_until is null;
 if n=0 and not exists(select 1 from pitacco_private.commercial_contracts cc where cc.store_id=p_store and not exists(select 1 from pitacco_private.fixo_activation_expirations ex where ex.contract_id=cc.id)) then
  select e.contract_id,e.invoice_id into c,inv from pitacco_private.fixo_activation_expirations e where e.store_id=p_store order by e.expired_at desc,e.contract_id desc limit 1;
  if found then
   rev:=pitacco_private.flex_effective_catalog_revision((now() at time zone 'America/Sao_Paulo')::date);
   return jsonb_build_object('state','eligible','contract_id',c,'invoice_id',inv,'terms_version',rev,'already_expired',true,'plans',coalesce((select jsonb_agg(x) from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision=rev and x->>'code' in ('free','complete') and coalesce((x->>'available')::boolean,true)),'[]'::jsonb));
  end if;
 end if;
 if n<>1 then return jsonb_build_object('state','not_available');end if;
 select cc.id,fp.first_due_at,fp.activated_at,fp.paid_until,fp.previous_flex_contract,fp.first_trial_grace
 into f from pitacco_private.commercial_contracts cc join pitacco_private.fixo_prepaid_state fp on fp.contract_id=cc.id
 where cc.store_id=p_store and cc.plan_code='complete' and cc.valid_until_at is null
 and fp.activated_at is null and fp.paid_until is null;
 c:=f.id;
 if f.first_trial_grace and exists(select 1 from pitacco_private.subscription_admin_controls a where a.store_id=p_store and a.trial_extension_until+interval '48 hours'>now()) then return jsonb_build_object('state','waiting');end if;
 if f.previous_flex_contract is not null or exists(select 1 from pitacco_private.commercial_contracts cc
 where cc.store_id=p_store and cc.id<>c and not exists(select 1 from pitacco_private.fixo_activation_expirations e where e.contract_id=cc.id))
 then return jsonb_build_object('state','needs_reconciliation');end if;
 select count(*) into n from pitacco_private.commercial_invoices where contract_id=c;
 if n<>1 then return jsonb_build_object('state','needs_reconciliation');end if;
 select i.id,i.due_at into inv,d from pitacco_private.commercial_invoices i where i.contract_id=c and i.kind='monthly';
 if not found then return jsonb_build_object('state','needs_reconciliation');end if;
 if now()<greatest(d,f.first_due_at)+interval '48 hours' then
  return jsonb_build_object('state','waiting','eligible_at',greatest(d,f.first_due_at)+interval '48 hours');
 end if;
 for fk in
  select con.conrelid::regclass as rel,a.attname as col,cardinality(con.conkey) as arity,ref.attname as ref_col
  from pg_constraint con
  join pg_attribute a on a.attrelid=con.conrelid and a.attnum=con.conkey[1]
  join pg_attribute ref on ref.attrelid=con.confrelid and ref.attnum=con.confkey[1]
  where con.contype='f' and con.confrelid='pitacco_private.commercial_invoices'::regclass
 loop
  if fk.arity<>1 or fk.ref_col<>'id' then activity:=true;exit;end if;
  execute format('select exists(select 1 from %s where %I=$1)',fk.rel,fk.col) into linked using inv;
  if linked then activity:=true;exit;end if;
 end loop;
 eligible:=pitacco_private.fixo_expiration_eligible(now(),f.first_due_at,d,f.activated_at,f.paid_until,activity);
 if not eligible then return jsonb_build_object('state','needs_reconciliation');end if;
 rev:=pitacco_private.flex_effective_catalog_revision((now() at time zone 'America/Sao_Paulo')::date);
 return jsonb_build_object('state','eligible','contract_id',c,'invoice_id',inv,'terms_version',rev,
  'plans',coalesce((select jsonb_agg(x) from pitacco_private.plan_catalog_versions v
   cross join lateral jsonb_array_elements(v.plans) x where v.revision=rev and x->>'code' in ('free','complete')
   and coalesce((x->>'available')::boolean,true)),'[]'::jsonb));
end
$f$;
create function public.pitacco_confirm_fixo_reselection(p_store uuid,p_contract uuid,p_plan text,p_terms text,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $f$
begin
 if auth.uid() is null or not (public.pitacco_is_platform_owner() or public.is_store_manager(p_store)) then
  raise exception 'Sem permissão' using errcode='42501';
 end if;
 return pitacco_private.reselect_after_unissued_fixo_expiration(p_store,p_contract,p_plan,p_terms,p_reason);
end
$f$;
revoke all on function public.pitacco_fixo_reselection_options(uuid),public.pitacco_confirm_fixo_reselection(uuid,uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_fixo_reselection_options(uuid),public.pitacco_confirm_fixo_reselection(uuid,uuid,text,text,text) to authenticated;


-- Preserve existing invoice pagination, permissions, provider fields and
-- historical values. Only rows with an authoritative expiration are relabelled.
-- The original function is private and cannot be used to bypass this view.
alter function public.pitacco_commercial_invoices(uuid,integer) set schema pitacco_private;
alter function pitacco_private.pitacco_commercial_invoices(uuid,integer) rename to fixo_expiration_original_invoices;
revoke all on function pitacco_private.fixo_expiration_original_invoices(uuid,integer) from public,anon,authenticated,service_role;
create function public.pitacco_commercial_invoices(p_store uuid,p_page integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare result jsonb; rows jsonb;
begin
 if auth.uid() is null or not (public.pitacco_is_platform_owner() or (p_store is not null and public.is_store_manager(p_store))) then
  raise exception 'Sem permissão' using errcode='42501';
 end if;
 result:=pitacco_private.fixo_expiration_original_invoices(p_store,p_page);
 select coalesce(jsonb_agg(case when e.invoice_id is null then r.item else
  r.item||jsonb_build_object('status','expired','expired_at',e.expired_at,'activation_pending',false,
  'asaas_reserved',false,'claim_status',null) end order by r.ord),'[]'::jsonb)
 into rows from jsonb_array_elements(result->'rows') with ordinality r(item,ord)
 left join pitacco_private.fixo_activation_expirations e on e.invoice_id=(r.item->>'id')::uuid;
 return jsonb_set(result,'{rows}',rows,true);
end
$f$;
revoke all on function public.pitacco_commercial_invoices(uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_commercial_invoices(uuid,integer) to authenticated;

-- Synthetic integration cases. No real store, user, or external payment.
do $integration$
declare
 u uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
 s uuid; s2 uuid; s3 uuid; req uuid; c uuid; inv uuid; new_c uuid; rev text;
 old_due timestamptz:=now()-interval '49 hours';
 plan text; job_result jsonb;
begin
 update pitacco_private.commercial_billing_control set require_selected_plan=true where singleton;
 insert into auth.users(id,email) values(u,u::text||'@example.invalid'),(outsider,outsider::text||'@example.invalid');
 insert into public.stores(name) values('Fixture expired Fixo to Flex') returning id into s;
 insert into public.stores(name) values('Fixture expired Fixo to Fixo') returning id into s2;
 insert into public.stores(name) values('Fixture reserved Asaas') returning id into s3;
 insert into public.store_members(store_id,user_id,role) values(s,u,'gestor'),(s2,u,'gestor'),(s3,u,'gestor');
 perform set_config('request.jwt.claim.sub',u::text,true);
 rev:=pitacco_private.flex_effective_catalog_revision((now() at time zone 'America/Sao_Paulo')::date);
 foreach plan in array array['free','complete'] loop
  if plan='complete' then s:=s2;end if;
  req:=public.pitacco_merchant_confirm_plan_change(s,'complete',rev);
  select contract_id into strict c from pitacco_private.fixo_prepaid_state where request_id=req;
  select id into strict inv from pitacco_private.commercial_invoices where contract_id=c;
  update pitacco_private.fixo_prepaid_state set first_due_at=old_due where contract_id=c;
  -- Reconstruct an older initial enrollment to avoid the same-day legacy unique key.
  update pitacco_private.commercial_contracts set effective_from=(old_due at time zone 'America/Sao_Paulo')::date where id=c;
  update pitacco_private.commercial_invoices set due_at=old_due,grace_until=old_due where id=inv;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  begin
   perform public.pitacco_confirm_fixo_reselection(s,c,plan,rev,'Fixture unauthorized');
   raise exception 'TEST unauthorized';
  exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',u::text,true);
  assert public.pitacco_fixo_reselection_options(s)->>'state'='eligible';
  if plan='free' then
   job_result:=pitacco_private.expire_unissued_fixo_batch(50);
   assert (job_result->>'expired')::int=1;
   assert exists(select 1 from pitacco_private.fixo_activation_expirations where invoice_id=inv and actor_id is null and origin='automatic');
   assert public.pitacco_fixo_reselection_options(s)->>'already_expired'='true';
   assert pitacco_private.commercial_plan_access(s)='selection_required';
   assert pitacco_private.commercial_orders_blocked(s);
  end if;
  new_c:=public.pitacco_confirm_fixo_reselection(s,c,plan,rev,'Fixture activation expired');
  assert new_c<>c;
  assert (select valid_until_at is not null from pitacco_private.commercial_contracts where id=c);
  assert (select status='cancelled' from pitacco_private.plan_change_requests where id=req);
  assert exists(select 1 from pitacco_private.commercial_invoices where id=inv);
  assert exists(select 1 from pitacco_private.fixo_activation_expirations where invoice_id=inv);
  assert exists(select 1 from jsonb_array_elements(public.pitacco_commercial_invoices(s,0)->'rows') x where x->>'id'=inv::text and x->>'status'='expired' and x->>'activation_pending'='false' and x->>'amount_cents'='5990');
  assert not has_function_privilege('authenticated','pitacco_private.fixo_expiration_original_invoices(uuid,integer)','execute');
  assert inv=pitacco_private.expire_unissued_fixo_activation(s,c,'Fixture replay');
  assert not exists(select 1 from pitacco_private.commercial_manual_payments where invoice_id=inv);
  begin
   insert into pitacco_private.commercial_manual_payments(invoice_id,amount_cents,reference,verified_by,note)
   values(inv,5990,'TEST-'||gen_random_uuid(),u,'Fixture late payment');
   raise exception 'TEST late payment accepted';
  exception when check_violation then null;end;
  if plan='free' then
   assert pitacco_private.commercial_plan_access(s)='ready';
   assert not pitacco_private.commercial_orders_blocked(s);
   assert (select plan_code='free' and terms->>'commission_scope'='all_sales' and (terms->>'trial_days')::int=0 from pitacco_private.commercial_contracts where id=new_c);
  else
   assert pitacco_private.commercial_plan_access(s)='payment_required';
   assert pitacco_private.commercial_orders_blocked(s);
   assert (select plan_code='complete' and (terms->>'trial_days')::int=0 from pitacco_private.commercial_contracts where id=new_c);
   assert exists(select 1 from pitacco_private.commercial_invoices where contract_id=new_c);
   assert (select activated_at is null from pitacco_private.fixo_prepaid_state where contract_id=new_c);
   assert exists(select 1 from jsonb_array_elements(public.pitacco_commercial_invoices(s,0)->'rows') x join pitacco_private.commercial_invoices ni on ni.id=(x->>'id')::uuid where ni.contract_id=new_c and x->>'status'<>'expired');
  end if;
 end loop;
 req:=public.pitacco_merchant_confirm_plan_change(s3,'complete',rev);
 select contract_id into strict c from pitacco_private.fixo_prepaid_state where request_id=req;
 select id into strict inv from pitacco_private.commercial_invoices where contract_id=c;
 update pitacco_private.fixo_prepaid_state set first_due_at=old_due where contract_id=c;
 update pitacco_private.commercial_invoices set due_at=old_due,grace_until=old_due where id=inv;
 insert into pitacco_private.asaas_commercial_customers(store_id,customer_id) values(s3,'cus_fixture');
 insert into pitacco_private.asaas_commercial_charges(invoice_id,customer_id) values(inv,'cus_fixture');
 begin
  perform pitacco_private.expire_unissued_fixo_activation(s3,c,'Fixture unresolved reservation');
  raise exception 'TEST unresolved reservation expired';
 exception when others then if sqlerrm like 'TEST %' then raise;end if;end;
 assert not exists(select 1 from pitacco_private.fixo_activation_expirations where invoice_id=inv);
 assert public.pitacco_fixo_reselection_options(s3)->>'state'='needs_reconciliation';
 assert (pitacco_private.expire_unissued_fixo_batch(50)->>'expired')::int=0;
 assert not has_function_privilege('authenticated','pitacco_private.expire_unissued_fixo_batch(integer)','execute');
 assert not has_function_privilege('anon','public.pitacco_confirm_fixo_reselection(uuid,uuid,text,text,text)','execute');
 assert has_function_privilege('authenticated','public.pitacco_confirm_fixo_reselection(uuid,uuid,text,text,text)','execute');
 assert not has_function_privilege('authenticated','pitacco_private.reselect_after_unissued_fixo_expiration(uuid,uuid,text,text,text)','execute');
 raise notice 'FIXO_RESELECTION_SYNTHETIC_CASES_OK';
end
$integration$;

-- Deliberately not committed: this file is a rollback-only rehearsal until
-- the public selection path, invoice UI, billing worker and late-payment
-- incident workflow are integrated. The checks run within this transaction.
do $tests$
declare d timestamptz:='2026-01-01 00:00:00+00';
begin
 if pitacco_private.fixo_expiration_eligible(d+interval '47 hours 59 minutes',d,d,null,null,false) then raise exception 'Early expiry';end if;
 if not pitacco_private.fixo_expiration_eligible(d+interval '48 hours',d,d,null,null,false) then raise exception 'Boundary failed';end if;
 if not pitacco_private.fixo_expiration_eligible(d+interval '49 hours',d,d,null,null,false) then raise exception 'Overdue failed';end if;
 if pitacco_private.fixo_expiration_eligible(d+interval '49 hours',d,d+interval '2 hours',null,null,false) then raise exception 'Later due ignored';end if;
 if pitacco_private.fixo_expiration_eligible(d+interval '49 hours',d,d,d,null,false) then raise exception 'Activated plan expired';end if;
 if pitacco_private.fixo_expiration_eligible(d+interval '49 hours',d,d,null,d+interval '1 month',false) then raise exception 'Paid coverage expired';end if;
 if pitacco_private.fixo_expiration_eligible(d+interval '49 hours',d,d,null,null,true) then raise exception 'Financial activity ignored';end if;
 if pitacco_private.fixo_expiration_eligible(d+interval '49 hours',d,d,null,null,null) then raise exception 'Unknown financial activity ignored';end if;
 if pitacco_private.fixo_expiration_eligible(d+interval '49 hours',null,d,null,null,false) then raise exception 'Missing due accepted';end if;
 raise notice 'FIXO_EXPIRATION_POLICY_9_CASES_OK';
end
$tests$;
rollback;
