-- CANDIDATE: production-shape rehearsal before publication.
-- Apply atomically only after isolated validation and coordinated frontend release.
begin;
set local lock_timeout='5s';

-- Preserve internal plan code and all Flex terms. This release assumes there are
-- no live Complete contracts, as observed on 19 Dec 2026.
do $$
begin
 if exists(select 1 from pitacco_private.commercial_contracts
 where plan_code='complete' and (valid_until_at is null or valid_until_at>now())) then
  raise exception 'Contrato mensal existente: reconciliar antes da instalação';
 end if;
end $$;

create or replace function pitacco_private.livre_monthly_cents(p_amount numeric)
returns bigint language plpgsql immutable set search_path='' as $$
begin
 -- Technical limit of public.subscriptions.monthly_amount numeric(12,2).
 if p_amount is null or p_amount::text in ('NaN','Infinity','-Infinity')
 or p_amount<2990 or p_amount>999999999999 or p_amount<>trunc(p_amount) then
  raise exception 'Informe uma mensalidade válida a partir de R$ 29,90' using errcode='22023';
 end if;
 return p_amount::bigint;
end $$;
revoke all on function pitacco_private.livre_monthly_cents(numeric) from public,anon,authenticated,service_role;

create or replace function pitacco_private.livre_catalog_terms(p_plans jsonb)
returns jsonb language sql immutable set search_path='' as $$
 select jsonb_agg(case when x->>'code'='complete' then
 x||jsonb_build_object('name','Pitacco Livre','pricing_model','merchant_chosen',
 'minimum_monthly_cents',2990,'suggested_monthly_cents',5990,
 'monthly_cents',5990,'commission_basis_points',0,'trial_days',15,
 'first_payment_grace_hours',48,'billing_cycle','monthly','description',
 'Você escolhe sua mensalidade a partir de R$ 29,90. Todas as funcionalidades, sem comissão Pitacco. 15 dias gratuitos para novos clientes elegíveis.')
 else x end order by n)
 from jsonb_array_elements(p_plans) with ordinality a(x,n)
$$;
revoke all on function pitacco_private.livre_catalog_terms(jsonb) from public,anon,authenticated,service_role;

create table pitacco_private.livre_catalog_map(
 original_revision text primary key references pitacco_private.plan_catalog_versions(revision),
 livre_revision text not null unique references pitacco_private.plan_catalog_versions(revision),
 effective_on date not null
);
alter table pitacco_private.livre_catalog_map enable row level security;
revoke all on pitacco_private.livre_catalog_map from public,anon,authenticated,service_role;
-- Preserve historical catalog records and all individual/default Flex rate history.
do $$
declare v record; current_rev text; target_rev text; today date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
 perform 1 from public.pitacco_plan_catalog_signal where singleton for update;
 current_rev:=pitacco_private.flex_effective_catalog_revision(today);
 for v in select revision,plans from pitacco_private.plan_catalog_versions
  where exists(select 1 from jsonb_array_elements(plans) x where x->>'code'='free')
    and exists(select 1 from jsonb_array_elements(plans) x where x->>'code'='complete')
 loop
  target_rev:='livre-'||md5(v.revision);
  insert into pitacco_private.plan_catalog_versions(revision,plans) values(target_rev,pitacco_private.livre_catalog_terms(v.plans));
  insert into pitacco_private.livre_catalog_map values(v.revision,target_rev,today);
 end loop;
 select livre_revision into target_rev from pitacco_private.livre_catalog_map where original_revision=current_rev;
 if target_rev is null then raise exception 'Catálogo comercial ativo não mapeado';end if;
 update public.pitacco_plan_catalog_signal set revision=target_rev where singleton;
end $$;
create or replace function pitacco_private.flex_effective_catalog_revision(p_day date)
returns text language sql stable set search_path='' as $$
 select coalesce((select m.livre_revision from pitacco_private.livre_catalog_map m
 where m.original_revision=b.revision and p_day>=m.effective_on),b.revision)
 from (select coalesce((select h.catalog_revision from pitacco_private.flex_rate_history h
 where h.store_id is null and h.catalog_revision is not null and h.effective_from<=p_day
 order by h.effective_from desc,h.id desc limit 1),
 (select s.revision from public.pitacco_plan_catalog_signal s where s.singleton)) as revision) b
$$;
-- New revisions created when an admin changes the Flex rate must retain Livre.
create function pitacco_private.livre_preserve_catalog_offer()
returns trigger language plpgsql set search_path='' as $$
begin
 if exists(select 1 from jsonb_array_elements(new.plans) x where x->>'code'='complete') then
  new.plans:=pitacco_private.livre_catalog_terms(new.plans);
 end if;
 return new;
end $$;
revoke all on function pitacco_private.livre_preserve_catalog_offer() from public,anon,authenticated,service_role;
create trigger livre_preserve_catalog_offer before insert on pitacco_private.plan_catalog_versions
for each row execute function pitacco_private.livre_preserve_catalog_offer();

alter table pitacco_private.plan_change_requests add column livre_monthly_cents bigint
 check(livre_monthly_cents between 2990 and 999999999999);
create table pitacco_private.livre_price_changes(
 id bigint generated always as identity primary key,
 contract_id uuid not null references pitacco_private.commercial_contracts(id),
 monthly_cents bigint not null check(monthly_cents between 2990 and 999999999999),
 effective_on date not null,
 actor_id uuid not null,
 created_at timestamptz not null default now()
);
alter table pitacco_private.livre_price_changes enable row level security;
revoke all on pitacco_private.livre_price_changes from public,anon,authenticated,service_role;
create index livre_price_change_lookup on pitacco_private.livre_price_changes(contract_id,effective_on desc,id desc);

create function pitacco_private.livre_invoice_cents(p_contract uuid,p_start date,p_initial numeric)
returns bigint language sql stable set search_path='' as $$
 select pitacco_private.livre_monthly_cents(coalesce((select monthly_cents from pitacco_private.livre_price_changes
 where contract_id=p_contract and effective_on<=p_start order by effective_on desc,id desc limit 1),p_initial))
$$;
revoke all on function pitacco_private.livre_invoice_cents(uuid,date,numeric) from public,anon,authenticated,service_role;

-- Patch exact production anchors, refusing unexpected definitions instead of
-- overwriting production-only logic or Flex cutover rules.
do $patch$
declare d text; a text; copy text;
begin
 select pg_get_functiondef('pitacco_private.ensure_fixo_prepaid_invoice(uuid)'::regprocedure) into d;
 if (length(d)-length(replace(d,'5990','')))/4<>2 then raise exception 'Emissão mensal divergente';end if;
 execute replace(d,'5990','pitacco_private.livre_invoice_cents(c.id,v_start,(c.terms->>''monthly_cents'')::numeric)');

 select pg_get_functiondef('pitacco_private.fixo_prepaid_manual_confirmed()'::regprocedure) into d;
 a:='if new.amount_cents<>5990 or i.amount_cents<>5990 then raise exception ''Valor inválido para o Completo Fixo'';end if;';
 if strpos(d,a)=0 then raise exception 'Liquidação mensal divergente';end if;
 d:=replace(d,a,$a$if new.amount_cents is distinct from i.amount_cents or i.amount_cents is null or i.amount_cents<2990 then raise exception 'Pagamento não corresponde ao valor da fatura mensal';end if;$a$);
 a:='values(c.store_id,''ativa'',59.90,';
 if strpos(d,a)=0 then raise exception 'Assinatura mensal divergente';end if;
 d:=replace(d,a,'values(c.store_id,''ativa'',i.amount_cents::numeric/100,');
 execute replace(d,'Completo Fixo ativado.','Pitacco Livre ativado.');

 select pg_get_functiondef('public.pitacco_register_store_plan(text,text,text,text)'::regprocedure) into d;
 a:='FUNCTION public.pitacco_register_store_plan(p_name text, p_document text, p_plan text, p_revision text)';
 if strpos(d,a)=0 then raise exception 'Assinatura de cadastro divergente';end if;
 copy:=replace(d,a,'FUNCTION public.pitacco_register_livre_store(p_name text, p_document text, p_plan text, p_revision text,p_monthly_cents bigint)');
 a:='if p_plan is null or p_plan not in (''free'',''complete'') then raise exception ''Escolha o plano'';end if;';
 if strpos(copy,a)=0 then raise exception 'Validação de cadastro divergente';end if;
 copy:=replace(copy,a,$a$if p_plan is distinct from 'complete' then raise exception 'Escolha o plano Livre';end if;
 perform pitacco_private.livre_monthly_cents(p_monthly_cents);$a$);
 a:='if p_plan=''complete'' and ((offer->>''monthly_cents'')::int<>5990 or (offer->>''commission_basis_points'')::int<>0 or (offer->>''trial_days'')::int<>15 or (offer->>''first_payment_grace_hours'')::int is distinct from 48) then raise exception ''Condições do Fixo divergentes'';end if;';
 if strpos(copy,a)=0 then raise exception 'Oferta de cadastro divergente';end if;
 copy:=replace(copy,a,$a$if offer->>'pricing_model' is distinct from 'merchant_chosen' or (offer->>'minimum_monthly_cents')::int is distinct from 2990 or (offer->>'commission_basis_points')::int is distinct from 0 or (offer->>'trial_days')::int is distinct from 15 or (offer->>'first_payment_grace_hours')::int is distinct from 48 then raise exception 'Condições do Livre divergentes';end if;
 offer:=offer||jsonb_build_object('monthly_cents',p_monthly_cents);$a$);
 a:='insert into pitacco_private.fixo_prepaid_state(contract_id,first_due_at,first_trial_grace) values(c,e,true);';
 if strpos(copy,a)=0 then raise exception 'Cadastro pré-pago divergente';end if;
 copy:=replace(copy,a,a||' update public.subscriptions set monthly_amount=p_monthly_cents::numeric/100 where public.subscriptions.store_id=s;');
 execute copy;
 -- The old endpoint remains available to Flex but cannot create a fixed-price
 -- contract silently after Livre appears in the catalog.
 a:='if offer is null then raise exception ''Plano indisponível'';end if;';
 if strpos(d,a)=0 then raise exception 'Guarda de cadastro divergente';end if;
 execute replace(d,a,a||$a$ if p_plan='complete' and offer->>'pricing_model'='merchant_chosen' then raise exception 'Escolha expressamente a mensalidade do Pitacco Livre';end if;$a$);

 select pg_get_functiondef('public.pitacco_request_plan_change(uuid,text,text)'::regprocedure) into d;
 a:='FUNCTION public.pitacco_request_plan_change(p_store uuid, p_plan text, p_terms text)';
 if strpos(d,a)=0 then raise exception 'Solicitação divergente';end if;
 copy:=replace(d,a,'FUNCTION pitacco_private.request_livre_plan_change(p_store uuid,p_plan text,p_terms text,p_monthly_cents bigint)');
 a:='perform 1 from public.stores where id=p_store for update;';
 if strpos(copy,a)=0 then raise exception 'Bloqueio de solicitação divergente';end if;
 copy:=replace(copy,a,$a$if p_plan is distinct from 'complete' or not exists(select 1 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision=p_terms and x->>'code'='complete' and x->>'pricing_model'='merchant_chosen') then raise exception 'Livre indisponível';end if;
 perform pitacco_private.livre_monthly_cents(p_monthly_cents);$a$||a);
 a:='existing.requested_plan=p_plan and existing.terms_version=p_terms';
 if strpos(copy,a)=0 then raise exception 'Reentrada de solicitação divergente';end if;
 copy:=replace(copy,a,a||' and existing.livre_monthly_cents=p_monthly_cents');
 a:='insert into pitacco_private.plan_change_requests(store_id,requested_by,requested_plan,terms_version) values(p_store,auth.uid(),p_plan,p_terms)';
 if strpos(copy,a)=0 then raise exception 'Registro de solicitação divergente';end if;
 copy:=replace(copy,a,'insert into pitacco_private.plan_change_requests(store_id,requested_by,requested_plan,terms_version,livre_monthly_cents) values(p_store,auth.uid(),p_plan,p_terms,p_monthly_cents)');
 execute copy;
 execute replace(d,'perform 1 from public.stores where id=p_store for update;',
 $a$if p_plan='complete' and exists(select 1 from pitacco_private.plan_catalog_versions v cross join lateral jsonb_array_elements(v.plans) x where v.revision=p_terms and x->>'code'='complete' and x->>'pricing_model'='merchant_chosen') then raise exception 'Escolha expressamente a mensalidade do Livre';end if;$a$||' perform 1 from public.stores where id=p_store for update;');

 select pg_get_functiondef('public.pitacco_merchant_confirm_plan_change(uuid,text,text)'::regprocedure) into d;
 a:='FUNCTION public.pitacco_merchant_confirm_plan_change(p_store uuid, p_plan text, p_terms text)';
 if strpos(d,a)=0 then raise exception 'Confirmação divergente';end if;
 copy:=replace(d,a,'FUNCTION public.pitacco_merchant_confirm_livre(p_store uuid,p_plan text,p_terms text,p_monthly_cents bigint)');
 a:='if p_plan is null or p_plan not in (''free'',''complete'') then raise exception ''Plano indisponível'';end if;';
 if strpos(copy,a)=0 then raise exception 'Confirmação de plano divergente';end if;
 copy:=replace(copy,a,$a$if p_plan is distinct from 'complete' then raise exception 'Plano indisponível';end if;
 perform pitacco_private.livre_monthly_cents(p_monthly_cents);$a$);
 a:='req:=public.pitacco_request_plan_change(p_store,p_plan,p_terms);';
 if strpos(copy,a)=0 then raise exception 'Fluxo de confirmação divergente';end if;
 copy:=replace(copy,a,'req:=pitacco_private.request_livre_plan_change(p_store,p_plan,p_terms,p_monthly_cents);');
 copy:=replace(copy,'r.status=''approved'' and r.terms_version=p_terms','r.status=''approved'' and r.terms_version=p_terms and r.livre_monthly_cents=p_monthly_cents');
 execute copy;

 select pg_get_functiondef('pitacco_private.schedule_requested_contract(uuid,date,text)'::regprocedure) into d;
 a:='if (offer->>''monthly_cents'')::integer is distinct from 5990 or (offer->>''commission_basis_points'')::integer is distinct from 0 then raise exception ''Condições do Completo Fixo divergentes'';end if;';
 if strpos(d,a)=0 then raise exception 'Agendamento de contrato divergente';end if;
 d:=replace(d,a,$a$if offer->>'pricing_model' is distinct from 'merchant_chosen' or (offer->>'commission_basis_points')::int is distinct from 0 then raise exception 'Confirme as condições vigentes do Livre';end if;
 offer:=offer||jsonb_build_object('monthly_cents',pitacco_private.livre_monthly_cents(r.livre_monthly_cents));$a$);
 execute replace(d,'Aguardando pagamento pré-pago de R$ 59,90.','Aguardando pagamento da mensalidade escolhida.');
end $patch$;
revoke all on function public.pitacco_register_livre_store(text,text,text,text,bigint),public.pitacco_merchant_confirm_livre(uuid,text,text,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_register_livre_store(text,text,text,text,bigint),public.pitacco_merchant_confirm_livre(uuid,text,text,bigint) to authenticated;
revoke all on function pitacco_private.request_livre_plan_change(uuid,text,text,bigint) from public,anon,authenticated,service_role;

-- Reselection after a prior unpaid activation: preserve all existing expiration,
-- ownership, no-second-trial and historical-payment safeguards.
do $$
declare d text; a text; copy text;
begin
 select pg_get_functiondef('pitacco_private.reselect_after_unissued_fixo_expiration(uuid,uuid,text,text,text)'::regprocedure) into d;
 a:='FUNCTION pitacco_private.reselect_after_unissued_fixo_expiration(p_store uuid, p_contract uuid, p_plan text, p_revision text, p_reason text)';
 if strpos(d,a)=0 then raise exception 'Assinatura de nova seleção divergente';end if;
 copy:=replace(d,a,'FUNCTION pitacco_private.reselect_livre_after_expiration(p_store uuid,p_contract uuid,p_plan text,p_revision text,p_reason text,p_monthly_cents bigint)');
 a:='if p_plan is null or p_plan not in (''free'',''complete'') then raise exception ''Plano inválido'';end if;';
 if strpos(copy,a)=0 then raise exception 'Guarda de nova seleção divergente';end if;
 copy:=replace(copy,a,$a$if p_plan is distinct from 'complete' then raise exception 'Escolha o Livre';end if;
 perform pitacco_private.livre_monthly_cents(p_monthly_cents);$a$);
 a:='if offer is null then raise exception ''Plano indisponível'';end if;';
 if strpos(copy,a)=0 then raise exception 'Oferta de nova seleção divergente';end if;
 copy:=replace(copy,a,a||$a$ if offer->>'pricing_model' is distinct from 'merchant_chosen' then raise exception 'Oferta Livre indisponível';end if;$a$);
 a:='insert into pitacco_private.plan_change_requests(store_id,requested_by,requested_plan,terms_version)';
 if strpos(copy,a)=0 or strpos(copy,'values(p_store,actor,p_plan,p_revision) returning id into req;')=0 then raise exception 'Registro de nova seleção divergente';end if;
 copy:=replace(copy,a,'insert into pitacco_private.plan_change_requests(store_id,requested_by,requested_plan,terms_version,livre_monthly_cents)');
 copy:=replace(copy,'values(p_store,actor,p_plan,p_revision) returning id into req;','values(p_store,actor,p_plan,p_revision,p_monthly_cents) returning id into req;');
 execute replace(copy,'Nova contratação Fixo não pode conceder teste','Nova contratação Livre não pode conceder teste');

 select pg_get_functiondef('public.pitacco_confirm_fixo_reselection(uuid,uuid,text,text,text)'::regprocedure) into d;
 a:='return pitacco_private.reselect_after_unissued_fixo_expiration(p_store,p_contract,p_plan,p_terms,p_reason);';
 if strpos(d,a)=0 then raise exception 'Nova seleção pública divergente';end if;
 execute replace(d,a,$a$if p_plan='complete' then raise exception 'Escolha expressamente a mensalidade do Pitacco Livre';end if;$a$||a);
end $$;
revoke all on function pitacco_private.reselect_livre_after_expiration(uuid,uuid,text,text,text,bigint) from public,anon,authenticated,service_role;
create function public.pitacco_confirm_livre_reselection(p_store uuid,p_contract uuid,p_plan text,p_terms text,p_reason text,p_monthly_cents bigint)
returns uuid language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not (public.pitacco_is_platform_owner() or public.is_store_manager(p_store)) then raise exception 'Sem permissão' using errcode='42501';end if;
 return pitacco_private.reselect_livre_after_expiration(p_store,p_contract,p_plan,p_terms,p_reason,p_monthly_cents);
end $$;
revoke all on function public.pitacco_confirm_livre_reselection(uuid,uuid,text,text,text,bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_confirm_livre_reselection(uuid,uuid,text,text,text,bigint) to authenticated;

-- Store-manager-only renewal change. Same prepaid-state lock as invoice
-- generation and settlement; never rewrite an issued invoice or its closure.
create function public.pitacco_set_livre_monthly_amount(p_store uuid,p_contract uuid,p_monthly_cents bigint,p_expected_invoice uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare st pitacco_private.fixo_prepaid_state%rowtype; c pitacco_private.commercial_contracts%rowtype; latest pitacco_private.commercial_invoices%rowtype; effective date; v_due timestamptz; today date:=(now() at time zone 'America/Sao_Paulo')::date;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform pitacco_private.livre_monthly_cents(p_monthly_cents);
 select * into st from pitacco_private.fixo_prepaid_state where contract_id=p_contract for update;
 if not found then raise exception 'Contrato indisponível';end if;
 select * into c from pitacco_private.commercial_contracts where id=p_contract and store_id=p_store and plan_code='complete' and valid_until_at is null and terms->>'pricing_model'='merchant_chosen';
 if not found or (st.activated_at is null and not st.first_trial_grace) then raise exception 'Contrato Livre não está ativo ou em teste';end if;
 select * into latest from pitacco_private.commercial_invoices where contract_id=c.id and kind='monthly' order by created_at desc,id desc limit 1;
 if latest.id is distinct from p_expected_invoice then raise exception 'As cobranças foram atualizadas. Recarregue antes de confirmar' using errcode='40001';end if;
 v_due:=coalesce(st.paid_until,st.first_due_at);
 if st.first_trial_grace and st.activated_at is null then
  v_due:=greatest(v_due,(select trial_extension_until from pitacco_private.subscription_admin_controls where store_id=p_store));
 end if;
 effective:=greatest((v_due at time zone 'America/Sao_Paulo')::date,latest.period_end);
 insert into pitacco_private.livre_price_changes(contract_id,monthly_cents,effective_on,actor_id) values(c.id,p_monthly_cents,effective,auth.uid());
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details) values(p_store,auth.uid(),'livre_price_changed',jsonb_build_object('contract_id',c.id,'monthly_cents',p_monthly_cents,'effective_on',effective,'latest_invoice',latest.id));
 return jsonb_build_object('monthly_cents',p_monthly_cents,'effective_on',effective);
end $$;
revoke all on function public.pitacco_set_livre_monthly_amount(uuid,uuid,bigint,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_set_livre_monthly_amount(uuid,uuid,bigint,uuid) to authenticated;

create function pitacco_private.livre_billing_state(p_store uuid)
returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('contract_id',c.id,'can_change',c.valid_until_at is null and (fp.activated_at is not null or fp.first_trial_grace),
 'monthly_cents',coalesce(i.amount_cents,(c.terms->>'monthly_cents')::bigint),
 'latest_invoice_id',i.id,'pending_monthly_cents',case when ch.monthly_cents is distinct from coalesce(i.amount_cents,(c.terms->>'monthly_cents')::bigint) then ch.monthly_cents end,
 'pending_effective_on',ch.effective_on)
 from pitacco_private.commercial_contracts c join pitacco_private.fixo_prepaid_state fp on fp.contract_id=c.id
 left join lateral(select id,amount_cents from pitacco_private.commercial_invoices where contract_id=c.id and kind='monthly' order by created_at desc,id desc limit 1)i on true
 left join lateral(select monthly_cents,effective_on from pitacco_private.livre_price_changes where contract_id=c.id order by id desc limit 1)ch on true
 where c.store_id=p_store and c.plan_code='complete' and c.terms->>'pricing_model'='merchant_chosen' and (c.valid_until_at is null or c.valid_until_at>now())
 order by c.created_at desc limit 1
$$;
revoke all on function pitacco_private.livre_billing_state(uuid) from public,anon,authenticated,service_role;

-- Retain the production options function's permissions, legacy request history,
-- and other fields, but consistently use the effective catalog and add Livre state.
do $$
declare d text; a text;
begin
 select pg_get_functiondef('public.pitacco_merchant_plan_options(uuid)'::regprocedure) into d;
 a:='FUNCTION public.pitacco_merchant_plan_options(p_store uuid)';
 if strpos(d,a)=0 then raise exception 'Opções comerciais divergentes';end if;
 execute replace(d,a,'FUNCTION pitacco_private.livre_previous_merchant_options(p_store uuid)');
end $$;
revoke all on function pitacco_private.livre_previous_merchant_options(uuid) from public,anon,authenticated,service_role;
create or replace function public.pitacco_merchant_plan_options(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare old_options jsonb;
begin
 if auth.uid() is null or not public.is_store_manager(p_store) then raise exception 'Sem permissão' using errcode='42501';end if;
 old_options:=pitacco_private.livre_previous_merchant_options(p_store);
 return old_options||public.pitacco_public_plan_offer()||jsonb_build_object('livre_billing',pitacco_private.livre_billing_state(p_store));
end $$;

-- Read models: the current payment amount follows the contracted invoice;
-- preserve existing status, entitlement and Flex behavior.
do $$
declare d text; a text;
begin
 select pg_get_functiondef('public.pitacco_store_subscription_status(uuid)'::regprocedure) into d;
 a:='case when pitacco_private.commercial_plan_access(p_store)=''selection_required'' then null else 59.90 end';
 if strpos(d,a)>0 then
  execute replace(d,a,$a$case when pitacco_private.commercial_plan_access(p_store)='selection_required' then null
   else coalesce((pitacco_private.livre_billing_state(p_store)->>'monthly_cents')::numeric/100,59.90) end$a$);
 elsif strpos(d,'59.90')>0 then raise exception 'Leitura de mensalidade divergente';end if;
 select pg_get_functiondef('public.pitacco_owner_subscription_details()'::regprocedure) into d;
 a:='case when commercial.plan_code in (''free'',''complete'') then (commercial.terms->>''monthly_cents'')::numeric/100 end';
 if strpos(d,a)>0 then
  execute replace(d,a,$a$case when commercial.plan_code='complete' then coalesce((pitacco_private.livre_billing_state(s.id)->>'monthly_cents')::numeric/100,(commercial.terms->>'monthly_cents')::numeric/100)
   when commercial.plan_code='free' then (commercial.terms->>'monthly_cents')::numeric/100 end$a$);
 elsif strpos(d,'commercial.terms')>0 and strpos(d,'monthly_cents')>0 then raise exception 'Leitura administrativa de mensalidade divergente';end if;
end $$;

notify pgrst,'reload schema';
commit;
