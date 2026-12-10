-- Apply AFTER flex-rate-history.sql and validate the live contract engine.
-- Administrative plan changes reuse the live merchant contract engine without
-- granting merchant permissions to the platform owner or broadening merchant RPCs.
-- Install only after rehearsal against the deployed schema.
do $patch$
declare d text; a text:='if auth.uid() is null or not public.is_store_manager(p_store) then'; n text;
begin
 foreach n in array array['pitacco_merchant_plan_options(uuid)','pitacco_request_plan_change(uuid,text,text)','pitacco_merchant_confirm_plan_change(uuid,text,text)'] loop
  select pg_get_functiondef(('public.'||n)::regprocedure) into d;
  if strpos(d,a)=0 then raise exception 'Unexpected merchant authorization: %',n;end if;
  d:=replace(d,a,'if auth.uid() is null or not public.pitacco_is_platform_owner() then');
  if n like 'pitacco_merchant_plan_options%' then
   d:=replace(d,'FUNCTION public.pitacco_merchant_plan_options(','FUNCTION pitacco_private.owner_plan_options_internal(');
  elsif n like 'pitacco_request_plan_change%' then
   d:=replace(d,'FUNCTION public.pitacco_request_plan_change(','FUNCTION pitacco_private.owner_request_plan_change_internal(');
  else
   if strpos(d,'public.pitacco_request_plan_change(p_store,p_plan,p_terms)')=0 then raise exception 'Unexpected contract engine';end if;
   d:=replace(d,'FUNCTION public.pitacco_merchant_confirm_plan_change(','FUNCTION pitacco_private.owner_confirm_plan_change_internal(');
   d:=replace(d,'public.pitacco_request_plan_change(p_store,p_plan,p_terms)','pitacco_private.owner_request_plan_change_internal(p_store,p_plan,p_terms)');
   d:=replace(d,'Migração automática confirmada pelo gestor da loja','Migração administrativa confirmada pelo Control Center');
  end if;
  execute d;
 end loop;
end $patch$;
revoke all on function pitacco_private.owner_plan_options_internal(uuid),pitacco_private.owner_request_plan_change_internal(uuid,text,text),pitacco_private.owner_confirm_plan_change_internal(uuid,text,text) from public,anon,authenticated,service_role;

create or replace function public.pitacco_owner_plan_options_for_store(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not public.pitacco_is_platform_owner() then raise exception 'Sem permissão' using errcode='42501';end if;
 if not exists(select 1 from public.stores where id=p_store) then raise exception 'Loja não encontrada';end if;
 return pitacco_private.owner_plan_options_internal(p_store);
end $f$;

create or replace function public.pitacco_owner_confirm_plan_change(p_store uuid,p_plan text,p_terms text,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $f$
declare req uuid; old_gate text; new_gate text;
begin
 if auth.uid() is null or not public.pitacco_is_platform_owner() then raise exception 'Sem permissão' using errcode='42501';end if;
 if length(btrim(coalesce(p_reason,''))) not between 5 and 500 then raise exception 'Justificativa inválida' using errcode='22023';end if;
 perform 1 from public.stores where id=p_store for update;
 if not found then raise exception 'Loja não encontrada';end if;
 old_gate:=pitacco_private.commercial_plan_access(p_store);
 -- An unpaid activation must follow the expiration/reconciliation workflow,
 -- never the generic administrative migration (including an already expired pilot).
 if exists(select 1 from pitacco_private.commercial_contracts c join pitacco_private.fixo_prepaid_state f on f.contract_id=c.id
  where c.store_id=p_store and f.activated_at is null
  and (c.valid_until_at is null or c.valid_until_at>now()))
 or (old_gate='selection_required' and exists(select 1 from pitacco_private.commercial_contracts c join pitacco_private.fixo_prepaid_state f on f.contract_id=c.id where c.store_id=p_store and f.activated_at is null))
 then raise exception 'A ativação Fixo anterior exige nova contratação pelo fluxo de vencimento ou conciliação';end if;
 req:=pitacco_private.owner_confirm_plan_change_internal(p_store,p_plan,p_terms);
 new_gate:=pitacco_private.commercial_plan_access(p_store);
 insert into pitacco_private.subscription_admin_audit(store_id,actor_id,action,details)
 values(p_store,auth.uid(),'owner_plan_change_confirmed',jsonb_build_object('request_id',req,'plan',p_plan,'terms',p_terms,'reason',btrim(p_reason),'plan_access_before',old_gate,'plan_access_after',new_gate));
 return req;
end $f$;
revoke all on function public.pitacco_owner_plan_options_for_store(uuid),public.pitacco_owner_confirm_plan_change(uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_owner_plan_options_for_store(uuid),public.pitacco_owner_confirm_plan_change(uuid,text,text,text) to authenticated;
notify pgrst,'reload schema';
