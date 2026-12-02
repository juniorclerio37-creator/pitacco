-- #247: server-side Firebase configuration. Apply before deploying updated senders.
begin;
create function pitacco_private.firebase_owner_guard()
returns void language plpgsql stable set search_path='' as $firebase$
begin
 perform pitacco_private.control_require('health',true);
 if not coalesce(public.pitacco_is_platform_owner(),false) then raise exception 'Ação exclusiva do proprietário' using errcode='42501';end if;
end $firebase$;
revoke all on function pitacco_private.firebase_owner_guard() from public,anon,authenticated;
create function public.pitacco_firebase_settings_status()
returns jsonb language plpgsql stable security definer set search_path='' as $firebase$
declare v jsonb;
begin
 perform pitacco_private.firebase_owner_guard();
 select decrypted_secret::jsonb into v from vault.decrypted_secrets where name='pitacco_fcm_managed_account' limit 1;
 return jsonb_build_object('managed',v is not null,'enabled',coalesce(v->>'enabled','false')='true','project_id',v#>>'{account,project_id}','updated_at',v->>'updated_at');
end $firebase$;
create function public.pitacco_firebase_settings_save(p_account jsonb,p_disable boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $firebase$
declare v_id uuid;v jsonb; clean jsonb;
begin
 perform pitacco_private.firebase_owner_guard();
 if p_disable is null then raise exception 'Ação inválida';end if;
 if p_disable then
  if p_account is not null then raise exception 'Ação inválida';end if;
  v:=jsonb_build_object('enabled',false,'updated_at',now());
 else
  if jsonb_typeof(p_account) is distinct from 'object' or octet_length(p_account::text)>24000 then raise exception 'Arquivo de credencial inválido';end if;
  if p_account->>'type' is distinct from 'service_account'
   or coalesce(p_account->>'project_id','') !~ '^[a-z0-9-]{4,100}$'
   or coalesce(p_account->>'client_email','') !~ '^[A-Za-z0-9._-]+@[A-Za-z0-9.-]+[.]iam[.]gserviceaccount[.]com$'
   or coalesce(p_account->>'private_key','') not like '-----BEGIN PRIVATE KEY-----%-----END PRIVATE KEY-----%'
   or length(coalesce(p_account->>'private_key','')) not between 200 and 16000
  then raise exception 'Credencial Firebase inválida';end if;
  clean:=jsonb_build_object('project_id',p_account->>'project_id','client_email',p_account->>'client_email','private_key',p_account->>'private_key');
  v:=jsonb_build_object('enabled',true,'updated_at',now(),'account',clean);
 end if;
 perform pg_advisory_xact_lock(hashtextextended('pitacco_fcm_managed_account',0));
 select id into v_id from vault.secrets where name='pitacco_fcm_managed_account' limit 1;
 if v_id is null then perform vault.create_secret(v::text,'pitacco_fcm_managed_account','Firebase account; server only');
 else perform vault.update_secret(v_id,v::text);end if;
 insert into pitacco_private.control_audit(actor,action,details) values(auth.uid(),case when p_disable then 'firebase_disabled' else 'firebase_configuration_saved' end,jsonb_build_object('project_id',v#>>'{account,project_id}'));
 return jsonb_build_object('saved',true,'managed',true,'enabled',not p_disable,'project_id',v#>>'{account,project_id}','updated_at',v->>'updated_at');
end $firebase$;
-- Dedicated service-role-only read. Never expose arbitrary Vault names or other secrets.
create function public.pitacco_firebase_runtime_account()
returns jsonb language sql stable security definer set search_path='' as $firebase$
 select decrypted_secret::jsonb from vault.decrypted_secrets where name='pitacco_fcm_managed_account' limit 1
$firebase$;
revoke all on function public.pitacco_firebase_settings_status(),public.pitacco_firebase_settings_save(jsonb,boolean) from public,anon;
grant execute on function public.pitacco_firebase_settings_status(),public.pitacco_firebase_settings_save(jsonb,boolean) to authenticated;
revoke all on function public.pitacco_firebase_runtime_account() from public,anon,authenticated;
grant execute on function public.pitacco_firebase_runtime_account() to service_role;
notify pgrst,'reload schema';
commit;
