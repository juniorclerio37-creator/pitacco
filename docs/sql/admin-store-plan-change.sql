-- Staged administrative plan changes and safe expiry for unpaid first Fixo invoices.
-- Provider reservations or proofs require reconciliation; never mark them paid.
begin;
create table if not exists pitacco_private.fixo_unpaid_cancellations(
 contract_id uuid primary key references pitacco_private.commercial_contracts(id),
 store_id uuid not null references public.stores(id),
 cancelled_at timestamptz not null default now(),
 actor_id uuid,
 reason text not null
);
alter table pitacco_private.fixo_unpaid_cancellations enable row level security;
revoke all on pitacco_private.fixo_unpaid_cancellations from public,anon,authenticated,service_role;

create or replace function pitacco_private.cancel_unpaid_fixo_local(p_store uuid,p_actor uuid,p_reason text,p_force boolean)
returns boolean language plpgsql security definer set search_path='' as $fn$
declare c pitacco_private.commercial_contracts%rowtype; f pitacco_private.fixo_prepaid_state%rowtype; expiry timestamptz;
begin
 perform 1 from public.stores where id=p_store for update;
 select cc.* into c from pitacco_private.commercial_contracts cc join pitacco_private.fixo_prepaid_state fp on fp.contract_id=cc.id
 where cc.store_id=p_store and cc.plan_code='complete' and cc.valid_until_at is null and (fp.activated_at is null or fp.paid_until+interval '48 hours'<=now())
 order by cc.created_at desc limit 1;
 if not found then return false;end if;
 -- Serialize with charge reservation and settlement before inspecting evidence.
 perform 1 from pitacco_private.commercial_invoices where contract_id=c.id order by id for update;
 select * into f from pitacco_private.fixo_prepaid_state where contract_id=c.id for update;
 expiry:=case when f.activated_at is not null then f.paid_until else greatest(f.first_due_at,case when f.first_trial_grace then (select trial_extension_until from pitacco_private.subscription_admin_controls where store_id=p_store) end) end;
 if (not p_force or f.activated_at is not null) and now()<expiry+interval '48 hours' then return false;end if;
 if p_force and f.activated_at is null and f.first_trial_grace and now()<expiry then raise exception 'Preserve o período gratuito vigente.';end if;
 if f.activated_at is null and exists(select 1 from pitacco_private.commercial_invoices i join pitacco_private.commercial_manual_payments p on p.invoice_id=i.id where i.contract_id=c.id) then return false;end if;
 -- A renewal can only end after paid coverage and the grace period expire.
 -- Do not discard older unresolved debts or a charge for a different cycle.
 if f.activated_at is not null and (
  not exists(select 1 from pitacco_private.commercial_invoices i where i.contract_id=c.id and i.kind='monthly' and i.due_at=f.paid_until and not exists(select 1 from pitacco_private.commercial_manual_payments p where p.invoice_id=i.id))
  or exists(select 1 from pitacco_private.commercial_invoices i where i.contract_id=c.id and (i.kind<>'monthly' or i.due_at is distinct from f.paid_until) and not exists(select 1 from pitacco_private.commercial_manual_payments p where p.invoice_id=i.id))
 ) then return false;end if;
 if exists(select 1 from pitacco_private.commercial_invoices i where i.contract_id=c.id and not exists(select 1 from pitacco_private.commercial_manual_payments p where p.invoice_id=i.id) and (
 (exists(select 1 from pitacco_private.asaas_commercial_charges a where a.invoice_id=i.id)
  and not exists(select 1 from pitacco_private.fixo_asaas_expiry_jobs q join pitacco_private.asaas_commercial_charges a on a.invoice_id=q.invoice_id
    where q.invoice_id=i.id and q.state='deleted' and q.verified_at is not null and q.verified_payment_id=a.payment_id and q.verified_customer_id=a.customer_id))
 or exists(select 1 from pitacco_private.commercial_payment_claims a where a.invoice_id=i.id)
 or exists(select 1 from pitacco_private.asaas_commercial_incidents a where a.invoice_id=i.id and (a.event_type<>'PAYMENT_DELETED' or not exists(select 1 from pitacco_private.fixo_asaas_expiry_jobs q where q.invoice_id=i.id and q.state='deleted' and q.verified_at is not null)))
 or exists(select 1 from pitacco_private.asaas_commercial_resolutions a where a.invoice_id=i.id))) then
  if p_force then raise exception 'Cobrança ou comprovante existente: concilie com o provedor antes de alterar.';end if;
  return false;
 end if;
 insert into pitacco_private.fixo_unpaid_cancellations(contract_id,store_id,actor_id,reason) values(c.id,p_store,p_actor,p_reason);
 update pitacco_private.commercial_contracts set valid_until_at=now() where id=c.id;
 -- Keep original amount and invoice identifiers for audit; do not accept payment.
 update pitacco_private.commercial_closings set state='review_required',details=details||jsonb_build_object('cancelled_unpaid_fixo',true),updated_at=now() where contract_id=c.id and not exists(select 1 from pitacco_private.commercial_invoices i join pitacco_private.commercial_manual_payments p on p.invoice_id=i.id where i.contract_id=commercial_closings.contract_id and i.kind=commercial_closings.kind and i.period_end=commercial_closings.period_end);
 if f.request_id is not null then
  update pitacco_private.plan_change_requests set status='cancelled',updated_at=now(),decided_by=p_actor,decision_note=p_reason where id=f.request_id and status in ('pending','in_review');
 end if;
 if p_actor is not null then
  insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details) values(p_store,p_actor,'unpaid_fixo_cancelled',jsonb_build_object('contract_id',c.id,'reason',p_reason));
 end if;
 return true;
end $fn$;
revoke all on function pitacco_private.cancel_unpaid_fixo_local(uuid,uuid,text,boolean) from public,anon,authenticated,service_role;

-- A cancellation is allowed only after the private cancellation record exists.
do $guards$
declare d text; a text; fn regprocedure;
begin
 foreach fn in array array['pitacco_private.guard_prepaid_request_cancel()'::regprocedure,'pitacco_private.guard_prepaid_plan_request()'::regprocedure] loop
  d:=pg_get_functiondef(fn);
  a:='where request_id=old.id';
  if strpos(d,a)=0 then a:='where fp.request_id=old.id';end if;
  if strpos(d,a)=0 then a:='where s.request_id=old.id';end if;
  if strpos(d,a)=0 then raise exception 'Prepaid cancellation guard changed: %',fn;end if;
  execute replace(d,a,a||' and not exists(select 1 from pitacco_private.fixo_unpaid_cancellations z join pitacco_private.fixo_prepaid_state f on f.contract_id=z.contract_id where f.request_id=old.id)');
 end loop;
 -- Historical closed contracts must not prevent a fresh selection.
 -- Allow a new contract on the same day after a genuinely ended contract.
 alter table pitacco_private.commercial_contracts drop constraint if exists commercial_contracts_store_day_plan_key;
 create unique index if not exists commercial_contracts_open_store_day_plan on pitacco_private.commercial_contracts(store_id,effective_from,plan_code) where valid_until_at is null;
 d:=pg_get_functiondef('pitacco_private.schedule_requested_contract(uuid,date,text)'::regprocedure);
 a:='if exists(select 1 from pitacco_private.commercial_contracts c where c.store_id=r.store_id) and';
 if strpos(d,a)=0 then raise exception 'Contract scheduling guard changed';end if;
 execute replace(d,a,'if exists(select 1 from pitacco_private.commercial_contracts c where c.store_id=r.store_id and (c.valid_until_at is null or c.valid_until_at>now())) and');
 -- Preserve paid and provider-linked invoices; show canceled local charges as canceled.
 d:=pg_get_functiondef('public.pitacco_commercial_invoices(uuid,integer)'::regprocedure);
 a:='pitacco_private.commercial_invoice_status(i.amount_cents,b.amount_cents,b.state,p.invoice_id is not null,i.due_at,i.grace_until) end as status';
 if strpos(d,a)=0 then raise exception 'Invoice display changed';end if;
 execute replace(d,a,'case when exists(select 1 from pitacco_private.fixo_unpaid_cancellations z where z.contract_id=i.contract_id) and coalesce((b.details->>''cancelled_unpaid_fixo'')::boolean,false) then ''cancelled'' else pitacco_private.commercial_invoice_status(i.amount_cents,b.amount_cents,b.state,p.invoice_id is not null,i.due_at,i.grace_until) end end as status');
 d:=pg_get_functiondef('public.pitacco_merchant_plan_options(uuid)'::regprocedure);
 a:='fp.request_id=c.id and fp.activated_at is null';
 if strpos(d,a)=0 then raise exception 'Plan status display changed';end if;
 execute replace(d,a,a||' and not exists(select 1 from pitacco_private.fixo_unpaid_cancellations z where z.contract_id=fp.contract_id)');
end $guards$;

create or replace function public.pitacco_owner_change_store_plan(p_store uuid,p_plan text,p_terms text,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $fn$
declare actor uuid:=auth.uid(); req uuid; result uuid; today date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
 if actor is null or not coalesce(public.pitacco_is_platform_owner(),false) or coalesce(auth.jwt()->>'aal','')<>'aal2' then raise exception 'Acesso exclusivo do proprietário com segundo fator' using errcode='42501';end if;
 if p_plan is null or p_plan not in ('free','complete') or length(btrim(coalesce(p_reason,''))) not between 5 and 500 then raise exception 'Plano ou justificativa inválidos';end if;
 if not exists(select 1 from public.stores where id=p_store) then raise exception 'Loja não encontrada';end if;
 perform 1 from public.stores where id=p_store for update;
 -- Use the same current catalog exposed by the owner UI (including rate overlays).
 if public.pitacco_owner_plan_catalog()->>'terms_version' is distinct from p_terms then raise exception 'Catálogo atualizado; recarregue as condições';end if;
 perform pitacco_private.cancel_unpaid_fixo_local(p_store,actor,'Cobrança Fixo expirada após 48 horas',false);
 if exists(select 1 from pitacco_private.commercial_contracts c left join pitacco_private.fixo_prepaid_state f on f.contract_id=c.id where c.store_id=p_store and c.plan_code=p_plan and (c.valid_until_at is null or c.valid_until_at>now()) and (f.contract_id is null or f.activated_at is not null or f.first_trial_grace)) then raise exception 'Plano já ativo ou programado';end if;
 if not exists(select 1 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision=p_terms and x->>'code'=p_plan and coalesce((x->>'available')::boolean,true)) then raise exception 'Plano indisponível';end if;
 if not exists(select 1 from pitacco_private.commercial_contracts c where c.store_id=p_store) and
 (exists(select 1 from pitacco_private.subscription_payments sp where sp.store_id=p_store and sp.paid_until>now()) or exists(select 1 from public.subscriptions su where su.store_id=p_store and su.due_date>today and su.monthly_amount>0)) then
  raise exception 'Existe cobertura anterior a preservar. Concilie antes de migrar.';
 end if;
 if p_plan='free' then perform pitacco_private.cancel_unpaid_fixo_local(p_store,actor,btrim(p_reason),true);end if;
 select id into req from pitacco_private.plan_change_requests where store_id=p_store and status in ('pending','in_review') for update;
 if found then raise exception 'Existe solicitação pendente; concilie antes de alterar';end if;
 insert into pitacco_private.plan_change_requests(store_id,requested_by,requested_plan,terms_version) values(p_store,actor,p_plan,p_terms) returning id into req;
 result:=pitacco_private.schedule_requested_contract(req,today,btrim(p_reason));
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details) values(p_store,actor,'owner_plan_change',jsonb_build_object('contract_id',result,'request_id',req,'plan',p_plan,'reason',btrim(p_reason)));
 return result;
end $fn$;
revoke all on function public.pitacco_owner_change_store_plan(uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_change_store_plan(uuid,text,text,text) to authenticated;

-- Merchant can explicitly refresh expired local charges; no new trial or courtesy.
create or replace function public.pitacco_merchant_expire_unpaid_fixo(p_store uuid)
returns boolean language plpgsql security definer set search_path='' as $fn$
begin
 if auth.uid() is null or not coalesce(public.is_store_manager(p_store),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 return pitacco_private.cancel_unpaid_fixo_local(p_store,auth.uid(),'Cobrança Fixo expirada após 48 horas',false);
end $fn$;
revoke all on function public.pitacco_merchant_expire_unpaid_fixo(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_merchant_expire_unpaid_fixo(uuid) to authenticated;


-- Reuse the commercial billing job; no separate schedule or user visit needed.
create or replace function pitacco_private.expire_local_fixo_batch()
returns integer language plpgsql security definer set search_path='' as $fn$
declare s record; n integer:=0;
begin
 for s in select st.id from public.stores st where exists(
  select 1 from pitacco_private.commercial_contracts c join pitacco_private.fixo_prepaid_state f on f.contract_id=c.id
  where c.store_id=st.id and c.valid_until_at is null and
  coalesce(f.paid_until,f.first_due_at)+interval '48 hours'<=now()
 ) order by st.id limit 100 for update of st skip locked
 loop
  begin
   if pitacco_private.cancel_unpaid_fixo_local(s.id,null,'Expiração automática de cobrança Fixo após 48 horas',false) then n:=n+1;end if;
  exception when lock_not_available or deadlock_detected or serialization_failure then
   -- Retry on the next existing billing cycle.
   null;
  end;
 end loop;
 return n;
end $fn$;
revoke all on function pitacco_private.expire_local_fixo_batch() from public,anon,authenticated,service_role;
do $batch$
declare d text; a text:='perform pitacco_private.refresh_commercial_closings();';
begin
 d:=pg_get_functiondef('pitacco_private.run_commercial_billing()'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Billing scheduler changed';end if;
 execute replace(d,a,a||' perform pitacco_private.expire_local_fixo_batch();');
end $batch$;

-- The server checks expiration even when a stale client calls the plan-change RPC.
do $self_service$
declare d text; a text:='-- An already scheduled contract or a paid contract is not a new purchase.';
begin
 d:=pg_get_functiondef('public.pitacco_merchant_confirm_plan_change(uuid,text,text)'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Merchant confirmation guard changed';end if;
 execute replace(d,a,'perform pitacco_private.cancel_unpaid_fixo_local(p_store,auth.uid(),''Cobrança Fixo expirada após 48 horas'',false);'||chr(10)||a);
end $self_service$;

-- Provider expiry state is durable and writable only by the server-side worker.
create table if not exists pitacco_private.fixo_asaas_expiry_jobs(
 invoice_id uuid primary key references pitacco_private.commercial_invoices(id),
 state text not null default 'pending' check(state in ('pending','working','uncertain','review_required','deleted','paid')),
 lease uuid, lease_until timestamptz, next_at timestamptz not null default now(),
 delete_attempted boolean not null default false,
 verified_payment_id text, verified_customer_id text, verified_at timestamptz,
 updated_at timestamptz not null default now()
);
alter table pitacco_private.fixo_asaas_expiry_jobs enable row level security;
revoke all on pitacco_private.fixo_asaas_expiry_jobs from public,anon,authenticated,service_role;

-- This helper is the single definition of external expiry eligibility.
-- Paid cycles, Flex commission, disputed invoices and any manual proofs are excluded.
create or replace function pitacco_private.fixo_external_expiry_eligible(p_invoice uuid)
returns boolean language sql stable security definer set search_path='' as $fn$
 select exists(
 select 1 from pitacco_private.commercial_invoices i
 join pitacco_private.commercial_contracts c on c.id=i.contract_id
 join pitacco_private.fixo_prepaid_state f on f.contract_id=c.id
 join pitacco_private.asaas_commercial_charges a on a.invoice_id=i.id
 join pitacco_private.commercial_closings b on b.contract_id=i.contract_id and b.kind=i.kind and b.period_end=i.period_end
 left join pitacco_private.subscription_admin_controls adm on adm.store_id=c.store_id
 where i.id=p_invoice and c.plan_code='complete' and c.valid_until_at is null
 and i.kind='monthly' and b.state='calculated' and i.amount_cents=b.amount_cents
 and now()>=greatest(i.due_at,case when f.activated_at is not null then f.paid_until
   when f.first_trial_grace then greatest(f.first_due_at,adm.trial_extension_until) else f.first_due_at end)+interval '48 hours'
 and (f.activated_at is null or i.due_at=f.paid_until)
 and (f.activated_at is not null or not exists(select 1 from pitacco_private.commercial_manual_payments p join pitacco_private.commercial_invoices pi on pi.id=p.invoice_id where pi.contract_id=c.id))
 and not exists(select 1 from pitacco_private.commercial_manual_payments p where p.invoice_id=i.id)
 and not exists(select 1 from pitacco_private.commercial_payment_claims p where p.invoice_id=i.id)
 and not exists(select 1 from pitacco_private.asaas_commercial_incidents x where x.invoice_id=i.id and x.event_type<>'PAYMENT_DELETED')
 and not exists(select 1 from pitacco_private.asaas_commercial_resolutions x where x.invoice_id=i.id)
 and not exists(select 1 from pitacco_private.commercial_invoices other where other.contract_id=c.id and other.id<>i.id
   and not exists(select 1 from pitacco_private.commercial_manual_payments p where p.invoice_id=other.id))
 and a.confirmed_at is null
 )
$fn$;
revoke all on function pitacco_private.fixo_external_expiry_eligible(uuid) from public,anon,authenticated,service_role;

-- Recover a reserved charge only by its exact external reference. A recent
-- reservation may still be in flight, so do not claim it immediately.
create or replace function public.pitacco_asaas_claim_fixo_expiry()
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare i record; token uuid:=gen_random_uuid(); j pitacco_private.fixo_asaas_expiry_jobs%rowtype;
begin
 if not exists(select 1 from pitacco_private.subscription_control where asaas_environment='production') then return null;end if;
 select ci.id,ci.amount_cents,a.customer_id,a.payment_id into i
 from pitacco_private.commercial_invoices ci join pitacco_private.asaas_commercial_charges a on a.invoice_id=ci.id
 left join pitacco_private.fixo_asaas_expiry_jobs q on q.invoice_id=ci.id
 where (q.invoice_id is null or (q.state in ('pending','working','uncertain','review_required') and q.next_at<=now() and (q.lease_until is null or q.lease_until<=now())))
 and a.created_at<=now()-interval '2 minutes' and pitacco_private.fixo_external_expiry_eligible(ci.id)
 order by coalesce(q.next_at,ci.due_at),ci.id limit 1 for update of ci skip locked;
 if not found then return null;end if;
 -- Recheck after obtaining invoice lock, which also serializes settlement.
 if not pitacco_private.fixo_external_expiry_eligible(i.id) then return null;end if;
 insert into pitacco_private.fixo_asaas_expiry_jobs(invoice_id,state,lease,lease_until,next_at)
 values(i.id,'working',token,now()+interval '3 minutes',now())
 on conflict(invoice_id) do update set state='working',lease=excluded.lease,lease_until=excluded.lease_until,updated_at=now()
 where fixo_asaas_expiry_jobs.state in ('pending','working','uncertain','review_required')
 and (fixo_asaas_expiry_jobs.lease_until is null or fixo_asaas_expiry_jobs.lease_until<=now())
 returning * into j;
 if not found then return null;end if;
 return jsonb_build_object('invoice_id',i.id,'amount_cents',i.amount_cents,'customer_id',i.customer_id,'payment_id',i.payment_id,'lease',token,'delete_attempted',j.delete_attempted);
end $fn$;
revoke all on function public.pitacco_asaas_claim_fixo_expiry() from public,anon,authenticated,service_role;
grant execute on function public.pitacco_asaas_claim_fixo_expiry() to service_role;

-- Persist the single permitted DELETE attempt before the network request.
create or replace function public.pitacco_asaas_start_fixo_delete(p_invoice uuid,p_lease uuid,p_payment text,p_customer text)
returns boolean language plpgsql security definer set search_path='' as $fn$
declare j pitacco_private.fixo_asaas_expiry_jobs%rowtype;
begin
 perform 1 from pitacco_private.commercial_invoices where id=p_invoice for update;
 select * into j from pitacco_private.fixo_asaas_expiry_jobs where invoice_id=p_invoice for update;
 if not found or j.state<>'working' or j.lease is distinct from p_lease or j.lease_until<=now() or j.delete_attempted
 or not pitacco_private.fixo_external_expiry_eligible(p_invoice) or p_payment is null or p_payment !~ '^pay_[A-Za-z0-9_-]{1,100}
commit;
 then return false;end if;
 update pitacco_private.asaas_commercial_charges set payment_id=p_payment where invoice_id=p_invoice and customer_id=p_customer and (payment_id is null or payment_id=p_payment);
 if not found then return false;end if;
 update pitacco_private.fixo_asaas_expiry_jobs set delete_attempted=true,updated_at=now() where invoice_id=p_invoice;
 return true;
end $fn$;
revoke all on function public.pitacco_asaas_start_fixo_delete(uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_asaas_start_fixo_delete(uuid,uuid,text,text) to service_role;

-- The local cancellation path accepts an existing Asaas reservation only
-- with durable, matched provider deletion evidence. A PAYMENT_DELETED webhook
-- alone is insufficient; all other incidents still block cancellation.

create or replace function public.pitacco_asaas_finish_fixo_expiry(p_invoice uuid,p_lease uuid,p_state text,p_payment text,p_customer text)
returns text language plpgsql security definer set search_path='' as $fn$
declare j pitacco_private.fixo_asaas_expiry_jobs%rowtype; s uuid; cents bigint; outcome text;
begin
 select c.store_id,i.amount_cents into s,cents from pitacco_private.commercial_invoices i join pitacco_private.commercial_contracts c on c.id=i.contract_id where i.id=p_invoice;
 if s is null then return 'not_linked';end if;
 perform 1 from public.stores where id=s for update;
 perform 1 from pitacco_private.commercial_invoices where id=p_invoice for update;
 select * into j from pitacco_private.fixo_asaas_expiry_jobs where invoice_id=p_invoice for update;
 if not found or j.state<>'working' or j.lease is distinct from p_lease or j.lease_until<=now() then return 'lease_lost';end if;
 if p_state is null or p_state not in ('deleted','paid','uncertain','review_required') then return 'invalid';end if;
 if exists(select 1 from pitacco_private.commercial_manual_payments where invoice_id=p_invoice) then
  update pitacco_private.fixo_asaas_expiry_jobs set state='paid',lease=null,lease_until=null,updated_at=now() where invoice_id=p_invoice;
  return 'paid';
 end if;
 if p_state in ('deleted','paid') then
  if p_payment is null or p_payment !~ '^pay_[A-Za-z0-9_-]{1,100}
commit;
 or not pitacco_private.fixo_external_expiry_eligible(p_invoice) then p_state:='review_required';
  else
   update pitacco_private.asaas_commercial_charges set payment_id=p_payment where invoice_id=p_invoice and customer_id=p_customer and (payment_id is null or payment_id=p_payment);
   if not found then p_state:='review_required';end if;
  end if;
 end if;
 if p_state='paid' then
  outcome:=public.pitacco_asaas_settle_commercial_invoice(p_payment,p_customer,p_invoice,cents);
  if outcome not in ('processed','duplicate') then p_state:='review_required';end if;
 end if;
 update pitacco_private.fixo_asaas_expiry_jobs set state=p_state,lease=null,lease_until=null,next_at=now()+interval '15 minutes',updated_at=now(),
 verified_payment_id=case when p_state='deleted' then p_payment else null end,
 verified_customer_id=case when p_state='deleted' then p_customer else null end,
 verified_at=case when p_state='deleted' then now() else null end where invoice_id=p_invoice;
 if p_state='deleted' then
  if not pitacco_private.cancel_unpaid_fixo_local(s,null,'Cobrança Fixo expirada e exclusão confirmada pelo Asaas',false) then
   update pitacco_private.fixo_asaas_expiry_jobs set state='review_required',next_at=now()+interval '15 minutes',updated_at=now() where invoice_id=p_invoice;
   return 'review_required';
  end if;
 end if;
 return p_state;
end $fn$;
revoke all on function public.pitacco_asaas_finish_fixo_expiry(uuid,uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_asaas_finish_fixo_expiry(uuid,uuid,text,text,text) to service_role;


-- Applies even before a provider reservation has been created.
create or replace function pitacco_private.fixo_invoice_after_deadline(p_invoice uuid)
returns boolean language sql stable security definer set search_path='' as $fn$
 select exists(select 1 from pitacco_private.commercial_invoices i
 join pitacco_private.commercial_contracts c on c.id=i.contract_id
 join pitacco_private.fixo_prepaid_state f on f.contract_id=c.id
 left join pitacco_private.subscription_admin_controls adm on adm.store_id=c.store_id
 where i.id=p_invoice and c.plan_code='complete' and i.kind='monthly'
 and (f.activated_at is null or i.due_at=f.paid_until)
 and now()>=greatest(i.due_at,case when f.activated_at is not null then f.paid_until when f.first_trial_grace then greatest(f.first_due_at,adm.trial_extension_until) else f.first_due_at end)+interval '48 hours'
 and not exists(select 1 from pitacco_private.commercial_manual_payments p where p.invoice_id=i.id))
$fn$;
revoke all on function pitacco_private.fixo_invoice_after_deadline(uuid) from public,anon,authenticated,service_role;

-- Once external expiry is being reconciled, prevent new checkout links or
-- payment reservations. Settlement of already-paid charges remains available.
do $expiry_guard$
declare d text; a text:='if not found then raise exception ''Cobrança indisponível'';end if;';
begin
 d:=pg_get_functiondef('public.pitacco_asaas_reserve_charge(uuid,uuid,text)'::regprocedure);
 if strpos(d,a)=0 then raise exception 'Asaas reservation guard changed';end if;
 execute replace(d,a,a||' if pitacco_private.fixo_invoice_after_deadline(p_invoice) or exists(select 1 from pitacco_private.fixo_asaas_expiry_jobs q where q.invoice_id=p_invoice and q.state<>''paid'') then raise exception ''Cobrança Fixo expirada em conciliação'';end if;');
 -- Put confirmed cancellation ahead of the generic deleted-webhook incident.
 d:=pg_get_functiondef('public.pitacco_commercial_invoices(uuid,integer)'::regprocedure);
 a:='case when pitacco_private.asaas_current_resolution(i.id)=''recovery_due''';
 if strpos(d,a)=0 then raise exception 'Asaas invoice view changed';end if;
 execute replace(d,a,'case when exists(select 1 from pitacco_private.fixo_asaas_expiry_jobs q where q.invoice_id=i.id and q.state=''deleted'') and coalesce((b.details->>''cancelled_unpaid_fixo'')::boolean,false) then ''cancelled'' when pitacco_private.asaas_current_resolution(i.id)=''recovery_due''');
end $expiry_guard$;

notify pgrst,'reload schema';
commit;
