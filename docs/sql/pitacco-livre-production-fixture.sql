-- TEST ONLY: the production re-selection orchestration supplied by the VPS
-- diagnostic. Expiration itself is represented only by an already-expired
-- fixture; no claim is made that the omitted expiration implementation was tested.
create table pitacco_private.fixo_activation_expirations(contract_id uuid primary key,store_id uuid,request_id uuid);
create function pitacco_private.expire_unissued_fixo_activation(p_store uuid,p_contract uuid,p_reason text)
returns void language plpgsql set search_path='' as $$
begin
 if not exists(select 1 from pitacco_private.fixo_activation_expirations where store_id=p_store and contract_id=p_contract) then
  raise exception 'Fixture supports already expired contracts only';
 end if;
end $$;
create function pitacco_private.reselect_after_unissued_fixo_expiration(p_store uuid, p_contract uuid, p_plan text, p_revision text, p_reason text)
 returns uuid language plpgsql set search_path='' as $$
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
end $$;
-- Production allows a new contract after the previous activation was expired.
do $patch$ declare d text; a text; begin
 select pg_get_functiondef('pitacco_private.schedule_requested_contract(uuid,date,text)'::regprocedure) into d;
 a:='if exists(select 1 from pitacco_private.commercial_contracts c where c.store_id=r.store_id) and';
 if strpos(d,a)=0 then raise exception 'Fixture scheduler mismatch';end if;
 execute replace(d,a,'if exists(select 1 from pitacco_private.commercial_contracts c where c.store_id=r.store_id and not exists(select 1 from pitacco_private.fixo_activation_expirations ex where ex.contract_id=c.id and ex.store_id=c.store_id)) and');
end $patch$;
