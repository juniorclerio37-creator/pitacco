-- Prevent a second self-service store for an already linked login identity.
-- Existing multi-store memberships and owner/admin provisioning remain intact.
begin;
create function pitacco_private.signup_email_state(p_user uuid)
returns text language plpgsql stable security definer set search_path='' as $$
declare e text;
begin
 if p_user is null then return 'unavailable'; end if;
 select lower(btrim(u.email)) into e from auth.users u where u.id=p_user;
 if nullif(e,'') is null then return 'unavailable';end if;
 if exists(select 1 from public.store_members m where m.user_id=p_user) then return 'linked';end if;
 if exists(select 1 from public.pitacco_signup_trials t where t.user_id=p_user) then return 'previous_registration';end if;
 if exists(select 1 from auth.users u where u.id<>p_user and lower(btrim(u.email))=e and
 (exists(select 1 from public.store_members m where m.user_id=u.id) or exists(select 1 from public.pitacco_signup_trials t where t.user_id=u.id))) then return 'previous_registration';end if;
 return 'available';
end $$;
revoke all on function pitacco_private.signup_email_state(uuid) from public,anon,authenticated;
create function pitacco_private.guard_signup_email(p_user uuid)
returns void language plpgsql security definer set search_path='' as $$
declare e text;
begin
 if p_user is null then raise exception 'Autenticação necessária' using errcode='42501';end if;
 select lower(btrim(u.email)) into e from auth.users u where u.id=p_user;
 if nullif(e,'') is null then raise exception 'Conta de e-mail indisponível' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtextextended('pitacco-signup-email:'||e,0));
 -- Existing self-service trials are returned idempotently by the original
 -- registration functions. Never create an additional store or reset a trial.
 if exists(select 1 from public.pitacco_signup_trials t where t.user_id=p_user) then return;end if;
 if pitacco_private.signup_email_state(p_user)<>'available' then
  raise exception 'Este e-mail já está vinculado a um cadastro. Acesse sua conta existente ou fale com o suporte.' using errcode='P0001';
 end if;
end $$;
revoke all on function pitacco_private.guard_signup_email(uuid) from public,anon,authenticated;
create function public.pitacco_signup_account_state()
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
 if auth.uid() is null then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object('state',pitacco_private.signup_email_state(auth.uid()));
end $$;
revoke all on function public.pitacco_signup_account_state() from public,anon,authenticated;
grant execute on function public.pitacco_signup_account_state() to authenticated;
do $patch$
declare f text; g text; signature text;
begin
 foreach signature in array array['public.pitacco_register_store(text,text)','public.pitacco_register_store_plan(text,text,text,text)'] loop
  select pg_get_functiondef(signature::regprocedure) into f;
  -- Both functions use PL/pgSQL. Insert the guard at the first block entry,
  -- before either takes its existing user-specific advisory lock.
  g:=regexp_replace(f,'(^|[\r\n])([[:blank:]]*begin[[:blank:]]*[\r\n]+)','\1\2 perform pitacco_private.guard_signup_email(auth.uid());'||chr(10),'i');
  if f=g then raise exception 'Signup guard anchor missing: %',signature;end if;
  execute g;
 end loop;
end $patch$;
notify pgrst,'reload schema';
commit;
