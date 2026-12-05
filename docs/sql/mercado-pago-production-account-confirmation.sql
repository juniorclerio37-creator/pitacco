-- Allow discovery only in the pre-authorized production pilot; no payments are enabled.
begin;
alter table pitacco_private.mp_production_pilot alter column expected_merchant_user_id drop not null;
create table if not exists pitacco_private.mp_production_oauth_pending(
 store_id uuid primary key references public.stores(id) on delete cascade,
 claim_id uuid not null unique references pitacco_private.mp_production_oauth_claim(id) on delete cascade,
 actor uuid not null, session_id uuid not null,
 platform_revision bigint not null check(platform_revision>0),
 merchant_user_id text not null check(merchant_user_id ~ '^[1-9][0-9]{0,29}$'),
 account_hint text not null check(length(account_hint)<=254),
 expires_at timestamptz not null, confirm_until timestamptz not null,
 key_id text not null check(key_id ~ '^[A-Za-z0-9_-]{1,64}$'),
 iv text not null check(iv ~ '^[A-Za-z0-9+/]{16}$'),
 ciphertext text not null check(length(ciphertext) between 24 and 43712 and ciphertext ~ '^[A-Za-z0-9+/]+={0,2}$')
);
alter table pitacco_private.mp_production_oauth_pending enable row level security;
revoke all on pitacco_private.mp_production_oauth_pending from public,anon,authenticated,service_role;
-- Retire direct commitment by the HTTP handler; only explicit authenticated confirmation may commit.
revoke execute on function public.pitacco_mp_production_oauth_commit(uuid,uuid,uuid,uuid,text,timestamptz,text,text,text) from public,anon,authenticated,service_role;
create or replace function public.pitacco_mp_production_oauth_stage(p_claim uuid,p_store uuid,p_actor uuid,p_session uuid,p_merchant_user_id text,p_account_hint text,p_expires_at timestamptz,p_key_id text,p_iv text,p_ciphertext text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_claim%rowtype; pilot pitacco_private.mp_production_pilot%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_claim where id=p_claim and store_id=p_store and actor=p_actor and session_id=p_session and consumed_at>now()-interval '60 seconds' and committed_at is null for update;
 if not found or exists(select 1 from pitacco_private.mp_production_oauth_claim where store_id=p_store and created_at>c.created_at) then raise exception 'Autorização inválida' using errcode='42501';end if;
 select * into pilot from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled for update;
 if not found or (pilot.expected_merchant_user_id is not null and pilot.expected_merchant_user_id is distinct from p_merchant_user_id) then raise exception 'Conta divergente' using errcode='42501';end if;
 if p_merchant_user_id is null or p_merchant_user_id !~ '^[1-9][0-9]{0,29}$' or p_expires_at is null or p_expires_at<=now() or p_expires_at>now()+interval '366 days' or exists(select 1 from pitacco_private.mp_production_oauth_pending where claim_id=p_claim) or exists(select 1 from pitacco_private.mp_production_oauth_connection where store_id=p_store) or exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Vínculo inválido';end if;
 delete from pitacco_private.mp_production_oauth_pending where store_id=p_store;
 insert into pitacco_private.mp_production_oauth_pending(store_id,claim_id,actor,session_id,platform_revision,merchant_user_id,account_hint,expires_at,confirm_until,key_id,iv,ciphertext)
 values(p_store,p_claim,p_actor,p_session,c.platform_revision,p_merchant_user_id,coalesce(p_account_hint,''),p_expires_at,least(p_expires_at,now()+interval '10 minutes'),p_key_id,p_iv,p_ciphertext);
 return jsonb_build_object('pending_confirmation',true,'claim_id',p_claim,'merchant_user_id',p_merchant_user_id,'account_hint',coalesce(p_account_hint,''));
end $f$;
create or replace function public.pitacco_mp_production_oauth_pending_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare p pitacco_private.mp_production_oauth_pending%rowtype;
begin
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 select t.* into p from pitacco_private.mp_production_oauth_pending t join pitacco_private.mp_production_oauth_claim c on c.id=t.claim_id where t.store_id=p_store and t.actor=auth.uid() and t.session_id::text=auth.jwt()->>'session_id' and t.confirm_until>now() and not exists(select 1 from pitacco_private.mp_production_oauth_claim n where n.store_id=p_store and n.created_at>c.created_at);
 if not found then return null;end if;
 return jsonb_build_object('pending_confirmation',true,'claim_id',p.claim_id,'merchant_user_id',p.merchant_user_id,'account_hint',p.account_hint);
end $f$;
create or replace function public.pitacco_mp_production_oauth_confirm(p_store uuid,p_claim uuid,p_merchant_user_id text,p_accept boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare p pitacco_private.mp_production_oauth_pending%rowtype; c pitacco_private.mp_production_oauth_claim%rowtype; pilot pitacco_private.mp_production_pilot%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 select * into p from pitacco_private.mp_production_oauth_pending where store_id=p_store and claim_id=p_claim and actor=auth.uid() and session_id::text=auth.jwt()->>'session_id' and confirm_until>now() for update;
 if not found or p_accept is null or p.merchant_user_id is distinct from p_merchant_user_id then raise exception 'Confirmação inválida' using errcode='42501';end if;
 if not p_accept then delete from pitacco_private.mp_production_oauth_pending where store_id=p_store;return jsonb_build_object('cancelled',true);end if;
 select * into c from pitacco_private.mp_production_oauth_claim where id=p.claim_id and committed_at is null for update;
 if not found or exists(select 1 from pitacco_private.mp_production_oauth_claim n where n.store_id=p_store and n.created_at>c.created_at) then raise exception 'Autorização substituída';end if;
 select * into pilot from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled for update;
 if not found or (pilot.expected_merchant_user_id is not null and pilot.expected_merchant_user_id is distinct from p.merchant_user_id) then raise exception 'Conta divergente' using errcode='42501';end if;
 if p.expires_at<=now() or exists(select 1 from pitacco_private.mp_production_oauth_connection where store_id=p_store) or exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=p.platform_revision and revoked_at is null) then raise exception 'Vínculo inválido';end if;
 update pitacco_private.mp_production_pilot set expected_merchant_user_id=p.merchant_user_id where singleton and store_id=p_store;
 insert into pitacco_private.mp_production_oauth_connection(store_id,merchant_user_id,platform_revision,credential_revision,expires_at) values(p_store,p.merchant_user_id,p.platform_revision,1,p.expires_at);
 insert into pitacco_private.integration_credential_vault(provider,environment,store_id,revision,key_id,iv,ciphertext) values('mercado-pago','production',p_store,1,p.key_id,p.iv,p.ciphertext);
 update pitacco_private.mp_production_oauth_claim set committed_at=now() where id=p.claim_id;
 delete from pitacco_private.mp_production_oauth_pending where store_id=p_store;
 return jsonb_build_object('connected',true,'environment','production','payments_enabled',false,'split_enabled',false);
end $f$;
revoke all on function public.pitacco_mp_production_oauth_stage(uuid,uuid,uuid,uuid,text,text,timestamptz,text,text,text),public.pitacco_mp_production_oauth_pending_status(uuid),public.pitacco_mp_production_oauth_confirm(uuid,uuid,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_production_oauth_stage(uuid,uuid,uuid,uuid,text,text,timestamptz,text,text,text) to service_role;
grant execute on function public.pitacco_mp_production_oauth_pending_status(uuid),public.pitacco_mp_production_oauth_confirm(uuid,uuid,text,boolean) to authenticated;
commit;
