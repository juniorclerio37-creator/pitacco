-- Dedicated bearer, generated in Vault. Never print it. No scheduler/activation.
begin;
set local lock_timeout='2s';
set local statement_timeout='20s';
do $prepare$
begin
 if to_regclass('vault.secrets') is null then raise exception 'Vault ausente';end if;
 if not exists(select 1 from vault.secrets where name='pitacco_fcm_managed_account') then raise exception 'Conta Firebase ausente';end if;
 if to_regprocedure('public.pitacco_firebase_runtime_account()') is null then raise exception 'RPC Firebase ausente';end if;
 if not has_function_privilege('service_role','public.pitacco_firebase_runtime_account()','EXECUTE')
 or has_function_privilege('anon','public.pitacco_firebase_runtime_account()','EXECUTE')
 or has_function_privilege('authenticated','public.pitacco_firebase_runtime_account()','EXECUTE') then raise exception 'Permissoes Firebase inesperadas';end if;
 if exists(select 1 from pitacco_private.merchant_push_settings where enabled) then raise exception 'Push lojista deve permanecer desligado';end if;
 if not exists(select 1 from vault.secrets where name='pitacco_merchant_push_cron_secret') then
  perform vault.create_secret(encode(extensions.gen_random_bytes(32),'hex'),'pitacco_merchant_push_cron_secret','Pitacco merchant-only cron bearer');
 end if;
end $prepare$;
create or replace function public.pitacco_verify_merchant_push_cron(p_token text)
returns boolean language plpgsql stable security definer set search_path='' as $verify$
declare v_secret text;
begin
 if p_token is null or p_token !~ '^[a-f0-9]{64}$' then return false;end if;
 select decrypted_secret into v_secret from vault.decrypted_secrets where name='pitacco_merchant_push_cron_secret' limit 1;
 return coalesce(extensions.digest(p_token,'sha256')=extensions.digest(v_secret,'sha256'),false);
end $verify$;
revoke all on function public.pitacco_verify_merchant_push_cron(text) from public,anon,authenticated;
grant execute on function public.pitacco_verify_merchant_push_cron(text) to service_role;
notify pgrst,'reload schema';
commit;
select 'AUTORIZACAO PUSH LOJISTA PREPARADA' as resultado;
