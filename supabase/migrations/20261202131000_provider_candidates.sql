-- Candidate credentials never replace the active provider configuration.
begin;
create function public.pitacco_provider_candidate_status()
returns jsonb language plpgsql stable security definer set search_path='' as $provider$
begin
 perform pitacco_private.firebase_owner_guard();
 return (select coalesce(jsonb_agg(jsonb_build_object('provider',p.provider,'configured',v.id is not null)),'[]'::jsonb)
 from unnest(array['asaas_production','asaas_sandbox','ifood_production','ifood_test','pagbank_production','pagbank_sandbox','mercadopago_production','mercadopago_test','99food_production','99food_sandbox']) as p(provider)
 left join vault.secrets v on v.name='pitacco_candidate_'||p.provider);
end $provider$;
create function public.pitacco_provider_candidate_save(p_provider text,p_credentials jsonb)
returns jsonb language plpgsql security definer set search_path='' as $provider$
declare sid uuid; clean jsonb; revision uuid:=gen_random_uuid();
begin
 perform pitacco_private.firebase_owner_guard();
 if p_provider is null or p_provider not in ('asaas_production','asaas_sandbox','ifood_production','ifood_test','pagbank_production','pagbank_sandbox','mercadopago_production','mercadopago_test','99food_production','99food_sandbox') or jsonb_typeof(p_credentials) is distinct from 'object' or octet_length(p_credentials::text)>8192 then raise exception 'Configuração inválida';end if;
 if p_provider in ('asaas_production','asaas_sandbox') then
  if p_credentials-array['api_key','webhook_token']<>'{}'::jsonb or (length(coalesce(p_credentials->>'api_key','')) not between 20 and 4096 or p_credentials->>'api_key' ~ '[[:space:][:cntrl:]]') or coalesce(p_credentials->>'webhook_token','') !~ '^[^[:space:][:cntrl:]]{32,255}$' or p_credentials->>'api_key'=p_credentials->>'webhook_token' then raise exception 'Credencial Asaas inválida';end if;
  clean:=jsonb_build_object('api_key',p_credentials->>'api_key','webhook_token',p_credentials->>'webhook_token');
 elsif p_provider in ('pagbank_production','pagbank_sandbox') then
  if p_credentials-array['client_id','client_secret','api_token']<>'{}'::jsonb
   or coalesce(p_credentials->>'client_id','') !~ '^[A-Za-z0-9_-]{8,200}$'
   or length(coalesce(p_credentials->>'client_secret','')) not between 8 and 2048
   or length(coalesce(p_credentials->>'api_token','')) not between 8 and 4096
   or p_credentials->>'client_secret' ~ '[[:space:][:cntrl:]]' or p_credentials->>'api_token' ~ '[[:space:][:cntrl:]]'
  then raise exception 'Credencial PagBank inválida';end if;
  clean:=jsonb_build_object('client_id',p_credentials->>'client_id','client_secret',p_credentials->>'client_secret','api_token',p_credentials->>'api_token');
 elsif p_provider in ('mercadopago_production','mercadopago_test') then
  if p_credentials-array['public_key','access_token','client_id','client_secret','webhook_secret']<>'{}'::jsonb
   or length(coalesce(p_credentials->>'public_key','')) not between 8 and 512
   or length(coalesce(p_credentials->>'access_token','')) not between 8 and 4096
   or coalesce(p_credentials->>'client_id','') !~ '^[A-Za-z0-9_-]{3,200}$'
   or length(coalesce(p_credentials->>'client_secret','')) not between 8 and 2048
   or length(coalesce(p_credentials->>'webhook_secret',''))>1024
   or exists(select 1 from jsonb_each(p_credentials) e where jsonb_typeof(e.value)<>'string' or (e.value#>>'{}') ~ '[[:space:][:cntrl:]]')
  then raise exception 'Credencial Mercado Pago inválida';end if;
  clean:=jsonb_build_object('public_key',p_credentials->>'public_key','access_token',p_credentials->>'access_token','client_id',p_credentials->>'client_id','client_secret',p_credentials->>'client_secret','webhook_secret',coalesce(p_credentials->>'webhook_secret',''));
 elsif p_provider in ('99food_production','99food_sandbox') then
  -- Opaque provider-issued credential package. No assumed 99Food API or outbound URL.
  if p_credentials-array['credential_package']<>'{}'::jsonb
   or jsonb_typeof(p_credentials->'credential_package') is distinct from 'string'
   or length(btrim(coalesce(p_credentials->>'credential_package',''))) not between 8 and 6000
  then raise exception 'Informe as credenciais oficiais fornecidas pela 99Food';end if;
  clean:=jsonb_build_object('credential_package',p_credentials->>'credential_package');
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
 where p_provider in ('asaas_production','asaas_sandbox','ifood_production','ifood_test','pagbank_production','pagbank_sandbox','mercadopago_production','mercadopago_test','99food_production','99food_sandbox') and name='pitacco_candidate_'||p_provider
$provider$;
revoke all on function public.pitacco_provider_candidate_status(),public.pitacco_provider_candidate_save(text,jsonb) from public,anon;
grant execute on function public.pitacco_provider_candidate_status(),public.pitacco_provider_candidate_save(text,jsonb) to authenticated;
revoke all on function public.pitacco_provider_candidate_read(text) from public,anon,authenticated;
grant execute on function public.pitacco_provider_candidate_read(text) to service_role;
notify pgrst,'reload schema';
commit;
