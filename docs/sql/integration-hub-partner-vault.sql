-- Additional global sandbox vault; existing 99Entrega vault is unaffected.
begin;
create table if not exists pitacco_private.integration_partner_vault_claim(
 id uuid primary key default gen_random_uuid(),provider text not null check(provider in ('uber-direct','lalamove','ifood-shipping')),
 actor uuid not null,session_id uuid not null,revision bigint not null,action text not null check(action in ('save','retest')),
 created_at timestamptz not null default now(),consumed_at timestamptz
);
alter table pitacco_private.integration_partner_vault_claim enable row level security;
revoke all on pitacco_private.integration_partner_vault_claim from public,anon,authenticated,service_role;
create table if not exists pitacco_private.integration_partner_vault_evidence(
 provider text primary key check(provider in ('uber-direct','lalamove','ifood-shipping')),revision bigint not null,actor uuid not null,
 tested_at timestamptz not null default now(),environment_verified boolean not null,
 account_verified boolean not null default false,homologated boolean not null default false
);
-- Existing installations already have the original two-provider constraints.
alter table pitacco_private.integration_partner_vault_claim drop constraint if exists integration_partner_vault_claim_provider_check;
alter table pitacco_private.integration_partner_vault_claim add constraint integration_partner_vault_claim_provider_check check(provider in ('uber-direct','lalamove','ifood-shipping'));
alter table pitacco_private.integration_partner_vault_evidence drop constraint if exists integration_partner_vault_evidence_provider_check;
alter table pitacco_private.integration_partner_vault_evidence add constraint integration_partner_vault_evidence_provider_check check(provider in ('uber-direct','lalamove','ifood-shipping'));
alter table pitacco_private.integration_partner_vault_evidence enable row level security;
revoke all on pitacco_private.integration_partner_vault_evidence from public,anon,authenticated,service_role;
create or replace function public.pitacco_partner_vault_status(p_provider text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare r bigint;e pitacco_private.integration_partner_vault_evidence%rowtype;
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('uber-direct','lalamove','ifood-shipping') then raise exception 'Fornecedor inválido' using errcode='22023';end if;
 select max(revision) into r from pitacco_private.integration_credential_vault where provider=p_provider and environment='sandbox' and store_id is null;
 select * into e from pitacco_private.integration_partner_vault_evidence where provider=p_provider and revision=r;
 return jsonb_build_object('configured',exists(select 1 from pitacco_private.integration_credential_vault where provider=p_provider and environment='sandbox' and store_id is null and revision=r and revoked_at is null),'revision',coalesce(r,0),'tested_at',e.tested_at,'environment_verified',coalesce(e.environment_verified,false),'account_verified',false,'homologated',false);
end $f$;
create or replace function public.pitacco_partner_vault_claim(p_provider text,p_revision bigint,p_action text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a uuid:=auth.uid();sid text:=auth.jwt()->>'session_id';r bigint;c uuid;
begin
 if a is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(a,sid) then raise exception 'Sem permissão' using errcode='42501';end if;
 if p_provider is null or p_provider not in ('uber-direct','lalamove','ifood-shipping') or p_action is null or p_action not in ('save','retest') then raise exception 'Parâmetros inválidos' using errcode='22023';end if;
 perform pg_advisory_xact_lock(hashtextextended('partner-vault:'||p_provider,0));
 select coalesce(max(revision),0) into r from pitacco_private.integration_credential_vault where provider=p_provider and environment='sandbox' and store_id is null;
 if p_revision is distinct from r or (p_action='retest' and not exists(select 1 from pitacco_private.integration_credential_vault where provider=p_provider and environment='sandbox' and store_id is null and revision=r and revoked_at is null)) then raise exception 'Atualize a situação' using errcode='40001';end if;
 if exists(select 1 from pitacco_private.integration_partner_vault_claim where actor=a and provider=p_provider and created_at>now()-interval '30 seconds') then raise exception 'Aguarde para tentar novamente' using errcode='55000';end if;
 delete from pitacco_private.integration_partner_vault_claim where created_at<now()-interval '1 day';
 r:=r+case when p_action='save' then 1 else 0 end;
 insert into pitacco_private.integration_partner_vault_claim(provider,actor,session_id,revision,action) values(p_provider,a,sid::uuid,r,p_action) returning id into c;
 return jsonb_build_object('claim',c,'provider',p_provider,'revision',r);
end $f$;
create or replace function public.pitacco_partner_vault_commit(p_claim uuid,p_provider text,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_partner_vault_claim%rowtype;r bigint;
begin
 if p_provider is null or p_provider not in ('uber-direct','lalamove','ifood-shipping') then raise exception 'Fornecedor inválido' using errcode='22023';end if;
 perform pg_advisory_xact_lock(hashtextextended('partner-vault:'||p_provider,0));
 select * into c from pitacco_private.integration_partner_vault_claim where id=p_claim and provider=p_provider for update;
 if not found or c.action<>'save' or c.consumed_at is not null or c.created_at<now()-interval '90 seconds' or not pitacco_private.integration_vault_owner_allowed(c.actor,c.session_id::text) then raise exception 'Autorização inválida' using errcode='42501';end if;
 select coalesce(max(revision),0) into r from pitacco_private.integration_credential_vault where provider=p_provider and environment='sandbox' and store_id is null;
 if c.revision<>r+1 then raise exception 'Atualize a situação' using errcode='40001';end if;
 insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values(p_provider,'sandbox',null,c.revision,p_key_id,p_iv,p_ciphertext);
 update pitacco_private.integration_credential_vault set revoked_at=now() where provider=p_provider and environment='sandbox' and store_id is null and revision<c.revision and revoked_at is null;
 update pitacco_private.integration_partner_vault_claim set consumed_at=now() where id=c.id;
 insert into pitacco_private.integration_partner_vault_evidence(provider,revision,actor,environment_verified) values(p_provider,c.revision,c.actor,p_provider='lalamove') on conflict(provider) do update set revision=excluded.revision,actor=excluded.actor,tested_at=now(),environment_verified=excluded.environment_verified,account_verified=false,homologated=false;
 return jsonb_build_object('configured',true,'provider',p_provider,'revision',c.revision,'environment_verified',p_provider='lalamove','homologated',false);
end $f$;
create or replace function public.pitacco_partner_vault_retest_read(p_claim uuid,p_provider text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.integration_partner_vault_claim%rowtype;v pitacco_private.integration_credential_vault%rowtype;
begin
 if p_provider is null or p_provider not in ('uber-direct','lalamove','ifood-shipping') then raise exception 'Fornecedor inválido' using errcode='22023';end if;
 perform pg_advisory_xact_lock(hashtextextended('partner-vault:'||p_provider,0));
 select * into c from pitacco_private.integration_partner_vault_claim where id=p_claim and provider=p_provider for update;
 if not found or c.action<>'retest' or c.consumed_at is not null or c.created_at<now()-interval '90 seconds' or not pitacco_private.integration_vault_owner_allowed(c.actor,c.session_id::text) then raise exception 'Autorização inválida' using errcode='42501';end if;
 select * into v from pitacco_private.integration_credential_vault where provider=p_provider and environment='sandbox' and store_id is null and revision=c.revision and revoked_at is null;
 if not found then raise exception 'Atualize a situação' using errcode='40001';end if;
 update pitacco_private.integration_partner_vault_claim set consumed_at=now() where id=c.id;
 return jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext,'revision',v.revision);
end $f$;
revoke all on function public.pitacco_partner_vault_status(text),public.pitacco_partner_vault_claim(text,bigint,text),public.pitacco_partner_vault_commit(uuid,text,text,text,text),public.pitacco_partner_vault_retest_read(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_partner_vault_status(text),public.pitacco_partner_vault_claim(text,bigint,text) to authenticated;
grant execute on function public.pitacco_partner_vault_commit(uuid,text,text,text,text),public.pitacco_partner_vault_retest_read(uuid,text) to service_role;
-- Service-only lookup for the explicitly enabled central Shipping test runtime.
-- Never returns production or per-store credentials. Caller decrypts using the
-- existing authenticated envelope context and pins the expected application ID.
create or replace function public.pitacco_ifood_shipping_vault_runtime(p_revision bigint)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare v pitacco_private.integration_credential_vault%rowtype;
begin
 select * into v from pitacco_private.integration_credential_vault
 where provider='ifood-shipping' and environment='sandbox' and store_id is null
 order by revision desc limit 1;
 if not found or v.revoked_at is not null or v.revision is distinct from p_revision then
  raise exception 'Credencial de teste indisponível' using errcode='42501';
 end if;
 return jsonb_build_object('version',1,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext,'revision',v.revision);
end $f$;
revoke all on function public.pitacco_ifood_shipping_vault_runtime(bigint) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_ifood_shipping_vault_runtime(bigint) to service_role;

commit;
