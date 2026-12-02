-- Production Asaas key rotation: same wallet, unchanged webhook token.
-- The service endpoint performs provider verification before committing.
begin;
create function public.pitacco_asaas_managed_runtime()
returns jsonb language sql stable security definer set search_path='' as $rotate$
 select decrypted_secret::jsonb from vault.decrypted_secrets where name='pitacco_asaas_managed_production'
$rotate$;
create function public.pitacco_asaas_rotation_status()
returns jsonb language plpgsql stable security definer set search_path='' as $rotate$
declare v jsonb;
begin
 perform pitacco_private.firebase_owner_guard();
 v:=public.pitacco_asaas_managed_runtime();
 return jsonb_build_object('managed',v is not null,'revision',v->>'revision','updated_at',v->>'updated_at','rollback_available',v->'previous' is not null);
end $rotate$;
create function public.pitacco_asaas_rotation_commit(p_actor uuid,p_action text,p_expected uuid,p_candidate uuid,p_legacy jsonb)
returns jsonb language plpgsql security definer set search_path='' as $rotate$
declare v jsonb; c jsonb; old_config jsonb; next_config jsonb; sid uuid; revision uuid:=gen_random_uuid();
begin
 if p_actor is null or not exists(select 1 from pitacco_private.platform_owner where user_id=p_actor) then raise exception 'Acesso negado' using errcode='42501';end if;
 if p_action is null or p_action not in ('activate','rollback') then raise exception 'Ação inválida';end if;
 perform pg_advisory_xact_lock(hashtextextended('pitacco_candidate_asaas_production',0));
 select id into sid from vault.secrets where name='pitacco_asaas_managed_production';
 v:=public.pitacco_asaas_managed_runtime();
 if (v->>'revision')::uuid is distinct from p_expected then raise exception 'Configuração alterada; teste novamente';end if;
 old_config:=coalesce(v->'current',p_legacy);
 if p_action='activate' then
  c:=public.pitacco_provider_candidate_read('asaas_production');
  if p_candidate is null or (c->>'revision')::uuid is distinct from p_candidate then raise exception 'Credencial alterada; teste novamente';end if;
  next_config:=c->'credentials';
 else
  next_config:=v->'previous';
 end if;
 if jsonb_typeof(old_config) is distinct from 'object' or jsonb_typeof(next_config) is distinct from 'object' or
 length(coalesce(next_config->>'api_key','')) not between 20 and 4096 or
 length(coalesce(old_config->>'api_key','')) not between 20 and 4096 or
 coalesce(next_config->>'webhook_token','') !~ '^[^[:space:][:cntrl:]]{32,255}$' or
 next_config->>'webhook_token' is distinct from old_config->>'webhook_token'
 then raise exception 'Rotação exige configuração anterior e webhook compatíveis';end if;
 v:=jsonb_build_object('revision',revision,'updated_at',now(),'current',next_config,'previous',old_config);
 if sid is null then perform vault.create_secret(v::text,'pitacco_asaas_managed_production','Asaas production rotation; server only');
 else perform vault.update_secret(sid,v::text);end if;
 insert into pitacco_private.control_audit(actor,action,details) values(p_actor,'asaas_credential_'||p_action,jsonb_build_object('revision',revision));
 return jsonb_build_object('saved',true,'managed',true,'revision',revision,'rollback_available',true);
end $rotate$;
revoke all on function public.pitacco_asaas_managed_runtime(),public.pitacco_asaas_rotation_commit(uuid,text,uuid,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.pitacco_asaas_managed_runtime(),public.pitacco_asaas_rotation_commit(uuid,text,uuid,uuid,jsonb) to service_role;
revoke all on function public.pitacco_asaas_rotation_status() from public,anon;
grant execute on function public.pitacco_asaas_rotation_status() to authenticated;
notify pgrst,'reload schema';
commit;
