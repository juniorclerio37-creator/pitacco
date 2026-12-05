-- Staged only. Requires integration-hub-vault.sql and integration-hub-vault-pilot.sql.
-- No provider calls, release flags, or access to plaintext credentials.
begin;
create table if not exists pitacco_private.mercado_pago_vault_claim (
 id uuid primary key default gen_random_uuid(), actor uuid not null, session_id uuid not null,
 environment text not null check(environment in ('sandbox','production')),
 revision bigint not null check(revision>0), created_at timestamptz not null default now(),
 consumed_at timestamptz
);
alter table pitacco_private.mercado_pago_vault_claim enable row level security;
revoke all on pitacco_private.mercado_pago_vault_claim from public,anon,authenticated,service_role;
create or replace function public.pitacco_mercado_pago_vault_status(p_environment text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare r bigint; active boolean;
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501'; end if;
 if p_environment is null or p_environment not in ('sandbox','production') then raise exception 'Ambiente inválido'; end if;
 select coalesce(max(revision),0),coalesce(bool_or(revoked_at is null),false) into r,active
 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment=p_environment and store_id is null;
 return jsonb_build_object('configured',active,'revision',r,'environment',p_environment,'homologated',false);
end $f$;
create or replace function public.pitacco_mercado_pago_vault_claim(p_environment text,p_expected_revision bigint)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a uuid:=auth.uid(); sid text:=auth.jwt()->>'session_id'; r bigint; c uuid;
begin
 if a is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(a,sid) then raise exception 'Sem permissão' using errcode='42501'; end if;
 if p_environment is null or p_environment not in ('sandbox','production') then raise exception 'Ambiente inválido'; end if;
 perform pg_advisory_xact_lock(51888595,1);
 select coalesce(max(revision),0) into r from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment=p_environment and store_id is null;
 if r is distinct from p_expected_revision then raise exception 'Atualize a situação' using errcode='40001'; end if;
 if exists(select 1 from pitacco_private.mercado_pago_vault_claim where actor=a and created_at>now()-interval '30 seconds') then raise exception 'Aguarde para tentar novamente' using errcode='55000'; end if;
 delete from pitacco_private.mercado_pago_vault_claim where created_at<now()-interval '30 days' and consumed_at is null;
 insert into pitacco_private.mercado_pago_vault_claim(actor,session_id,environment,revision) values(a,sid::uuid,p_environment,r+1) returning id into c;
 return jsonb_build_object('claim',c,'revision',r+1,'environment',p_environment);
end $f$;
create or replace function public.pitacco_mercado_pago_vault_commit(p_claim uuid,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mercado_pago_vault_claim%rowtype; r bigint;
begin
 perform pg_advisory_xact_lock(51888595,1);
 select * into c from pitacco_private.mercado_pago_vault_claim where id=p_claim for update;
 if not found or c.consumed_at is not null or c.created_at<now()-interval '90 seconds' or not pitacco_private.integration_vault_owner_allowed(c.actor,c.session_id::text) then raise exception 'Autorização inválida' using errcode='42501'; end if;
 select coalesce(max(revision),0) into r from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment=c.environment and store_id is null;
 if c.revision<>r+1 then raise exception 'Atualize a situação' using errcode='40001'; end if;
 insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('mercado-pago',c.environment,null,c.revision,p_key_id,p_iv,p_ciphertext);
 update pitacco_private.integration_credential_vault set revoked_at=now() where provider='mercado-pago' and environment=c.environment and store_id is null and revision<c.revision and revoked_at is null;
 update pitacco_private.mercado_pago_vault_claim set consumed_at=now() where id=c.id;
 return jsonb_build_object('configured',true,'revision',c.revision,'environment',c.environment,'homologated',false);
end $f$;
revoke all on function public.pitacco_mercado_pago_vault_status(text),public.pitacco_mercado_pago_vault_claim(text,bigint),public.pitacco_mercado_pago_vault_commit(uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mercado_pago_vault_status(text),public.pitacco_mercado_pago_vault_claim(text,bigint) to authenticated;
grant execute on function public.pitacco_mercado_pago_vault_commit(uuid,text,text,text) to service_role;
commit;
