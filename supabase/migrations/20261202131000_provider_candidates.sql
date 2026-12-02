-- Candidate credentials never replace the active provider configuration.
begin;
create function public.pitacco_provider_candidate_status()
returns jsonb language plpgsql stable security definer set search_path='' as $provider$
begin
 perform pitacco_private.firebase_owner_guard();
 return (select coalesce(jsonb_agg(jsonb_build_object('provider',p.provider,'configured',v.id is not null,'updated_at',v.updated_at)),'[]'::jsonb)
 from unnest(array['asaas_production','asaas_sandbox','ifood_production','ifood_test']) as p(provider)
 left join vault.secrets v on v.name='pitacco_candidate_'||p.provider);
end $provider$;
create function public.pitacco_provider_candidate_save(p_provider text,p_credentials jsonb)
returns jsonb language plpgsql security definer set search_path='' as $provider$
declare sid uuid; clean jsonb; revision uuid:=gen_random_uuid();
begin
 perform pitacco_private.firebase_owner_guard();
 if p_provider is null or p_provider not in ('asaas_production','asaas_sandbox','ifood_production','ifood_test') or jsonb_typeof(p_credentials) is distinct from 'object' or octet_length(p_credentials::text)>8192 then raise exception 'Configuração inválida';end if;
 if p_provider in ('asaas_production','asaas_sandbox') then
  if p_credentials-array['api_key','webhook_token']<>'{}'::jsonb or (length(coalesce(p_credentials->>'api_key','')) not between 20 and 4096 or p_credentials->>'api_key' ~ '[[:space:][:cntrl:]]') or coalesce(p_credentials->>'webhook_token','') !~ '^[^[:space:][:cntrl:]]{32,255}$' or p_credentials->>'api_key'=p_credentials->>'webhook_token' then raise exception 'Credencial Asaas inválida';end if;
  clean:=jsonb_build_object('api_key',p_credentials->>'api_key','webhook_token',p_credentials->>'webhook_token');
 else
  if p_credentials-array['client_id','client_secret']<>'{}'::jsonb or coalesce(p_credentials->>'client_id','') !~ '^[A-Za-z0-9_-]{8,200}$' or (length(coalesce(p_credentials->>'client_secret','')) not between 8 and 2048 or p_credentials->>'client_secret' ~ '[[:space:][:cntrl:]]') then raise exception 'Credencial iFood inválida';end if;
  clean:=jsonb_build_object('client_id',p_credentials->>'client_id','client_secret',p_credentials->>'client_secret');
 end if;
 perform pg_advisory_xact_lock(hashtextextended('pitacco_candidate_'||p_provider,0));
 select id into sid from vault.secrets where name='pitacco_candidate_'||p_provider;
 clean:=jsonb_build_object('revision',revision,'credentials',clean);
 if sid is null then perform vault.create_secret(clean::text,'pitacco_candidate_'||p_provider,'Staged provider credential; not active');
 else perform vault.update_secret(sid,clean::text);end if;
 insert into pitacco_private.control_audit(actor,action,details) values(auth.uid(),'provider_candidate_saved',jsonb_build_object('provider',p_provider,'revision',revision));
 return jsonb_build_object('saved',true,'provider',p_provider,'revision',revision,'active',false);
end $provider$;
create function public.pitacco_provider_candidate_read(p_provider text)
returns jsonb language sql stable security definer set search_path='' as $provider$
 select decrypted_secret::jsonb from vault.decrypted_secrets
 where p_provider in ('asaas_production','asaas_sandbox','ifood_production','ifood_test') and name='pitacco_candidate_'||p_provider
$provider$;
revoke all on function public.pitacco_provider_candidate_status(),public.pitacco_provider_candidate_save(text,jsonb) from public,anon;
grant execute on function public.pitacco_provider_candidate_status(),public.pitacco_provider_candidate_save(text,jsonb) to authenticated;
revoke all on function public.pitacco_provider_candidate_read(text) from public,anon,authenticated;
grant execute on function public.pitacco_provider_candidate_read(text) to service_role;
notify pgrst,'reload schema';
commit;
