-- Issue #336: review-stage core, NOT a production migration.
-- Run only in an isolated database. Public RPC/UI and provider reconciliation
-- are intentionally not wired until the entire payment lifecycle is validated.
begin;

create table pitacco_private.fixo_activation_expirations (
 invoice_id uuid primary key references pitacco_private.commercial_invoices(id),
 contract_id uuid not null unique references pitacco_private.commercial_contracts(id),
 store_id uuid not null references public.stores(id),
 request_id uuid references pitacco_private.plan_change_requests(id),
 expired_at timestamptz not null,
 actor_id uuid not null,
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
create function pitacco_private.expire_unissued_fixo_activation(
 p_store uuid,p_contract uuid,p_reason text
) returns uuid language plpgsql security invoker set search_path='' as $f$
declare
 actor uuid:=auth.uid();
 c pitacco_private.commercial_contracts%rowtype;
 f pitacco_private.fixo_prepaid_state%rowtype;
 i pitacco_private.commercial_invoices%rowtype;
 existing uuid;
 ts timestamptz;
 n bigint;
 activity boolean;
begin
 if actor is null or not (public.pitacco_is_platform_owner() or public.is_store_manager(p_store)) then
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
 if f.request_id is not null then
   perform 1 from pitacco_private.plan_change_requests r where r.id=f.request_id and r.store_id=p_store for update;
   if not found then raise exception 'Solicitação divergente'; end if;
 end if;
 -- Fail closed for ANY existing financial linkage, even rejected claims or an
 -- Asaas reservation without payment_id; those need provider-aware reconciliation.
 select exists(select 1 from pitacco_private.asaas_commercial_charges x where x.invoice_id=i.id)
 or exists(select 1 from pitacco_private.asaas_commercial_incidents x where x.invoice_id=i.id)
 or exists(select 1 from pitacco_private.asaas_commercial_resolutions x where x.invoice_id=i.id)
 or exists(select 1 from pitacco_private.commercial_manual_payments x where x.invoice_id=i.id)
 or exists(select 1 from pitacco_private.commercial_payment_claims x where x.invoice_id=i.id)
 or exists(select 1 from pitacco_private.flex_invoice_review_baselines x where x.invoice_id=i.id)
 or exists(select 1 from pitacco_private.flex_invoice_adjustment_applications x where x.target_invoice_id=i.id)
 into activity;
 ts:=clock_timestamp();
 if not pitacco_private.fixo_expiration_eligible(ts,f.first_due_at,i.due_at,f.activated_at,f.paid_until,activity) then
   raise exception 'Cobrança não elegível; concilie ou aguarde o vencimento mais 48h';
 end if;
 insert into pitacco_private.fixo_activation_expirations(invoice_id,contract_id,store_id,request_id,expired_at,actor_id,reason)
 values(i.id,c.id,p_store,f.request_id,ts,actor,btrim(p_reason));
 update pitacco_private.commercial_contracts set valid_until_at=ts where id=c.id;
 -- Keep request unchanged until the existing cancellation triggers and
 -- scheduling RPC are integrated. Do not call this transition in production yet.
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details)
 values(p_store,actor,'fixo_activation_expired',jsonb_build_object('invoice_id',i.id,'contract_id',c.id,'request_id',f.request_id,'expired_at',ts,'reason',btrim(p_reason)));
 return i.id;
end
$f$;
revoke all on function pitacco_private.expire_unissued_fixo_activation(uuid,uuid,text) from public,anon,authenticated,service_role;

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
