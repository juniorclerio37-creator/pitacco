-- Staged pilot: owner-only 99Entrega sandbox-intended credential onboarding.
-- No production enablement, merchant credential collection or provider operations.
begin;
create table if not exists pitacco_private.integration_vault_claim(
 id uuid primary key default gen_random_uuid(), actor uuid not null, session_id uuid not null,
 revision bigint not null, action text not null default 'save' check(action in ('save','retest')), created_at timestamptz not null default now(), consumed_at timestamptz
);
alter table pitacco_private.integration_vault_claim enable row level security;
revoke all on pitacco_private.integration_vault_claim from public,anon,authenticated,service_role;
create table if not exists pitacco_private.integration_vault_audit(
 id uuid primary key default gen_random_uuid(), actor uuid not null, revision bigint not null,
 action text not null check(action='99entrega_sandbox_credential_saved'),created_at timestamptz not null default now()
);
alter table pitacco_private.integration_vault_audit enable row level security;
revoke all on pitacco_private.integration_vault_audit from public,anon,authenticated,service_role;
create or replace function pitacco_private.integration_vault_owner_allowed(p_actor uuid,p_session text)
returns boolean language sql stable set search_path='' as $f$
 select exists(select 1 from pitacco_private.platform_owner o join auth.sessions s on s.user_id=o.user_id
 join auth.users u on u.id=o.user_id where o.user_id=p_actor and s.id::text=p_session
 and (s.not_after is null or s.not_after>now()) and (u.banned_until is null or u.banned_until<=now()))
$f$;
revoke all on function pitacco_private.integration_vault_owner_allowed(uuid,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_vault_status()
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare r bigint;
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 select max(v.revision) into r from pitacco_private.integration_credential_vault v where v.provider='99entrega' and v.environment='sandbox' and v.store_id is null and v.revoked_at is null;
 return jsonb_build_object('configured',r is not null,'revision',coalesce(r,0),'environment_verified',false,'homologated',false);
end $f$;
create or replace function public.pitacco_99entrega_vault_claim(p_expected_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a uuid:=auth.uid(); sid text:=auth.jwt()->>'session_id'; r bigint; c uuid;
begin
 if a is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(a,sid) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform pg_advisory_xact_lock(992026,1);
 select coalesce(max(v.revision),0) into r from pitacco_private.integration_credential_vault v where v.provider='99entrega' and v.environment='sandbox' and v.store_id is null;
 if p_expected_revision is distinct from r then raise exception 'Atualize a situação' using errcode='40001';end if;
 if exists(select 1 from pitacco_private.integration_vault_claim where actor=a and created_at>now()-interval '30 seconds') then raise exception 'Aguarde para tentar novamente' using errcode='55000';end if;
 delete from pitacco_private.integration_vault_claim where created_at<now()-interval '1 day';
 insert into pitacco_private.integration_vault_claim(actor,session_id,revision) values(a,sid::uuid,r+1) returning id into c;
 return jsonb_build_object('claim',c,'revision',r+1);
end $f$;
-- Reuse the global pilot claim and audit ledgers, with a separate store scope.
alter table pitacco_private.integration_vault_claim add column if not exists store_id uuid references public.stores(id) on delete cascade;
alter table pitacco_private.integration_vault_audit add column if not exists store_id uuid;
create or replace function pitacco_private.integration_99entrega_vault_scope_allowed(p_store uuid,p_actor uuid,p_session text)
returns boolean language plpgsql stable set search_path='' as $f$
begin
 if p_store is null then return pitacco_private.integration_vault_owner_allowed(p_actor,p_session);end if;
 return coalesce(pitacco_private.integration_sandbox_enrollment_allowed(p_store,p_actor,p_session),false);
end $f$;
revoke all on function pitacco_private.integration_99entrega_vault_scope_allowed(uuid,uuid,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_99entrega_store_vault_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare r bigint;v_configured boolean;
begin
 if p_store is null or auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_99entrega_vault_scope_allowed(p_store,auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 select coalesce(max(v.revision),0) into r from pitacco_private.integration_credential_vault v where v.provider='99entrega' and v.environment='sandbox' and v.store_id=p_store;
 select exists(select 1 from pitacco_private.integration_credential_vault v where v.provider='99entrega' and v.environment='sandbox' and v.store_id=p_store and v.revision=r and v.revoked_at is null) into v_configured;
 return jsonb_build_object('configured',v_configured,'revision',r,'store_id',p_store,'environment_verified',false,'homologated',false);
end $f$;
create or replace function public.pitacco_99entrega_store_vault_claim(p_store uuid,p_expected_revision bigint,p_action text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a uuid:=auth.uid();sid text:=auth.jwt()->>'session_id';r bigint;c uuid;st jsonb;
begin
 if p_store is null or a is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_99entrega_vault_scope_allowed(p_store,a,sid) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_action is null or p_action not in ('save','retest') then raise exception 'Ação inválida' using errcode='22023';end if;
 perform pg_advisory_xact_lock(992026,1);
 st:=public.pitacco_99entrega_store_vault_status(p_store);r:=(st->>'revision')::bigint;
 if p_expected_revision is distinct from r or (p_action='retest' and st->>'configured' is distinct from 'true') then raise exception 'Atualize a situação' using errcode='40001';end if;
 if exists(select 1 from pitacco_private.integration_vault_claim where actor=a and created_at>now()-interval '30 seconds') then raise exception 'Aguarde para tentar novamente' using errcode='55000';end if;
 delete from pitacco_private.integration_vault_claim where created_at<now()-interval '1 day';
 if p_action='save' then r:=r+1;end if;
 insert into pitacco_private.integration_vault_claim(actor,session_id,revision,action,store_id) values(a,sid::uuid,r,p_action,p_store) returning id into c;
 return jsonb_build_object('claim',c,'revision',r,'store_id',p_store);
end $f$;
revoke all on function public.pitacco_99entrega_store_vault_status(uuid),public.pitacco_99entrega_store_vault_claim(uuid,bigint,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_store_vault_status(uuid),public.pitacco_99entrega_store_vault_claim(uuid,bigint,text) to authenticated;
-- Called only by the trusted Edge Function after authentication and encryption.
create or replace function public.pitacco_99entrega_vault_commit(p_claim uuid,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_vault_claim%rowtype; r bigint;
begin
 perform pg_advisory_xact_lock(992026,1);
 select * into c from pitacco_private.integration_vault_claim where id=p_claim for update;
 if not found or c.action<>'save' or c.consumed_at is not null or c.created_at<now()-interval '90 seconds' or not pitacco_private.integration_99entrega_vault_scope_allowed(c.store_id,c.actor,c.session_id::text) then raise exception 'Autorização inválida' using errcode='42501';end if;
 select coalesce(max(v.revision),0) into r from pitacco_private.integration_credential_vault v where v.provider='99entrega' and v.environment='sandbox' and v.store_id is not distinct from c.store_id;
 if c.revision<>r+1 then raise exception 'Atualize a situação' using errcode='40001';end if;
 insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext)
 values('99entrega','sandbox',c.store_id,c.revision,p_key_id,p_iv,p_ciphertext);
 update pitacco_private.integration_credential_vault set revoked_at=now() where provider='99entrega' and environment='sandbox' and store_id is not distinct from c.store_id and revision<c.revision and revoked_at is null;
 update pitacco_private.integration_vault_claim set consumed_at=now() where id=c.id;
 insert into pitacco_private.integration_vault_audit(actor,revision,action,store_id) values(c.actor,c.revision,'99entrega_sandbox_credential_saved',c.store_id);
 return jsonb_build_object('configured',true,'revision',c.revision,'environment_verified',false,'homologated',false)||case when c.store_id is null then '{}'::jsonb else jsonb_build_object('store_id',c.store_id) end;
end $f$;
revoke all on function public.pitacco_99entrega_vault_status(),public.pitacco_99entrega_vault_claim(bigint),public.pitacco_99entrega_vault_commit(uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_vault_status(),public.pitacco_99entrega_vault_claim(bigint) to authenticated;
grant execute on function public.pitacco_99entrega_vault_commit(uuid,text,text,text) to service_role;
-- Re-test reads a single current encrypted revision, using a separate single-use claim.
create or replace function public.pitacco_99entrega_vault_retest_claim(p_expected_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a uuid:=auth.uid(); sid text:=auth.jwt()->>'session_id'; r bigint; c uuid;
begin
 if a is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(a,sid) then raise exception 'Sem permissão' using errcode='42501';end if;
 perform pg_advisory_xact_lock(992026,1);
 select max(v.revision) into r from pitacco_private.integration_credential_vault v where v.provider='99entrega' and v.environment='sandbox' and v.store_id is null and v.revoked_at is null;
 if r is null or p_expected_revision is distinct from r then raise exception 'Atualize a situação' using errcode='40001';end if;
 if exists(select 1 from pitacco_private.integration_vault_claim where actor=a and created_at>now()-interval '30 seconds') then raise exception 'Aguarde para tentar novamente' using errcode='55000';end if;
 delete from pitacco_private.integration_vault_claim where created_at<now()-interval '1 day';
 insert into pitacco_private.integration_vault_claim(actor,session_id,revision,action) values(a,sid::uuid,r,'retest') returning id into c;
 return jsonb_build_object('claim',c,'revision',r);
end $f$;
create or replace function public.pitacco_99entrega_vault_retest_read(p_claim uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_vault_claim%rowtype; v pitacco_private.integration_credential_vault%rowtype;
begin
 perform pg_advisory_xact_lock(992026,1);
 select * into c from pitacco_private.integration_vault_claim where id=p_claim for update;
 if not found or c.action<>'retest' or c.consumed_at is not null or c.created_at<now()-interval '90 seconds' or not pitacco_private.integration_99entrega_vault_scope_allowed(c.store_id,c.actor,c.session_id::text) then raise exception 'Autorização inválida' using errcode='42501';end if;
 select * into v from pitacco_private.integration_credential_vault where provider='99entrega' and environment='sandbox' and store_id is not distinct from c.store_id and revision=c.revision and revoked_at is null;
 if not found then raise exception 'Atualize a situação' using errcode='40001';end if;
 update pitacco_private.integration_vault_claim set consumed_at=now() where id=c.id;
 return jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext,'revision',v.revision)||case when c.store_id is null then '{}'::jsonb else jsonb_build_object('store_id',c.store_id) end;
end $f$;
revoke all on function public.pitacco_99entrega_vault_retest_claim(bigint),public.pitacco_99entrega_vault_retest_read(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_99entrega_vault_retest_claim(bigint) to authenticated;
grant execute on function public.pitacco_99entrega_vault_retest_read(uuid) to service_role;

commit;
