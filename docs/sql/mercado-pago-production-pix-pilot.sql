-- Single controlled R$1.00 pilot attempt per store. No checkout integration or commission.
begin;
create table if not exists pitacco_private.mp_production_pix_attempt(
 id uuid primary key default gen_random_uuid(),
 store_id uuid not null unique references public.stores(id) on delete restrict,
 actor uuid not null, session_id uuid not null,
 merchant_user_id text not null check(merchant_user_id ~ '^[1-9][0-9]{0,29}$'),
 platform_revision bigint not null, credential_revision bigint not null,
 amount_cents integer not null check(amount_cents=100),
 payer_binding text not null check(payer_binding ~ '^[0-9a-f]{64}$'),
 authorized_at timestamptz not null default now(),
 claimed_at timestamptz,
 dispatch_state text not null default 'authorized' check(dispatch_state in ('authorized','claimed','unknown','recorded')),
 payment_id text unique check(payment_id ~ '^[1-9][0-9]{0,29}$'),
 payment_status text check(payment_status in ('pending','in_process','approved','rejected','cancelled','refunded','charged_back')),
 observed_at timestamptz,
 check((dispatch_state='recorded')=(payment_id is not null)),
 check((payment_id is null)=(payment_status is null)),
 check((dispatch_state='authorized')=(claimed_at is null))
);
alter table pitacco_private.mp_production_pix_attempt enable row level security;
revoke all on pitacco_private.mp_production_pix_attempt from public,anon,authenticated,service_role;
-- Explicitly opt in at the database after authorization flow and signed webhook are verified.
alter table pitacco_private.mp_production_pilot add column if not exists pix_enabled boolean not null default false;
create or replace function public.pitacco_mp_pilot_pix_authorize(p_store uuid,p_merchant_user_id text,p_amount_cents integer,p_confirm boolean,p_payer_binding text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_connection%rowtype; a pitacco_private.mp_production_pix_attempt%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 if p_confirm is distinct from true or p_amount_cents is distinct from 100 or p_payer_binding is null or p_payer_binding !~ '^[0-9a-f]{64}$' then raise exception 'Confirmação explícita de R$ 1,00 necessária' using errcode='22023';end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now();
 if not found or c.merchant_user_id is distinct from p_merchant_user_id or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=c.merchant_user_id) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Piloto indisponível' using errcode='42501';end if;
 insert into pitacco_private.mp_production_pix_attempt(store_id,actor,session_id,merchant_user_id,platform_revision,credential_revision,amount_cents,payer_binding)
 values(p_store,auth.uid(),(auth.jwt()->>'session_id')::uuid,c.merchant_user_id,c.platform_revision,c.credential_revision,100,p_payer_binding) returning * into a;
 return jsonb_build_object('attempt_id',a.id,'amount_cents',100,'merchant_user_id',a.merchant_user_id,'dispatch_state',a.dispatch_state);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_claim(p_store uuid,p_actor uuid,p_session uuid,p_attempt uuid,p_payer_binding text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; v pitacco_private.integration_credential_vault%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and actor=p_actor and session_id=p_session and payer_binding=p_payer_binding and dispatch_state='authorized' and authorized_at>now()-interval '5 minutes' for update;
 if not found then raise exception 'Tentativa indisponível' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now() and merchant_user_id=a.merchant_user_id and platform_revision=a.platform_revision and credential_revision=a.credential_revision;
 if not found or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=a.merchant_user_id) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=a.platform_revision and revoked_at is null) then raise exception 'Vínculo indisponível' using errcode='42501';end if;
 select * into v from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=a.credential_revision and revoked_at is null;
 if not found then raise exception 'Credencial indisponível' using errcode='42501';end if;
 update pitacco_private.mp_production_pix_attempt set dispatch_state='claimed',claimed_at=now() where id=a.id;
 return jsonb_build_object('attempt',jsonb_build_object('id',a.id,'store_id',p_store,'merchant_user_id',a.merchant_user_id,'amount_cents',100,'authorized',true,'dispatch_state','claimed'),'credential',jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext),'expires_at',c.expires_at);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_record(p_store uuid,p_actor uuid,p_session uuid,p_attempt uuid,p_payment_id text,p_status text,p_amount_cents integer,p_merchant_user_id text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and actor=p_actor and dispatch_state in ('claimed','unknown','recorded') for update;
 if not found or a.amount_cents is distinct from p_amount_cents or a.merchant_user_id is distinct from p_merchant_user_id then raise exception 'Tentativa divergente' using errcode='42501';end if;
 if p_payment_id is null and p_status is null and a.payment_id is null then
  update pitacco_private.mp_production_pix_attempt set dispatch_state='unknown' where id=a.id;
  return jsonb_build_object('dispatch_state','unknown');
 end if;
 if p_payment_id is null or p_payment_id !~ '^[1-9][0-9]{0,29}$' or p_status is null or p_status not in ('pending','in_process','approved','rejected','cancelled','refunded','charged_back') or (a.payment_id is not null and a.payment_id is distinct from p_payment_id) then raise exception 'Pagamento divergente' using errcode='22023';end if;
 if a.payment_status in ('approved','rejected','cancelled','refunded','charged_back') and p_status is distinct from a.payment_status and not (a.payment_status='approved' and p_status in ('refunded','charged_back')) then raise exception 'Transição não autorizada' using errcode='22023';end if;
 update pitacco_private.mp_production_pix_attempt set dispatch_state='recorded',payment_id=p_payment_id,payment_status=p_status,observed_at=now() where id=a.id;
 return jsonb_build_object('dispatch_state','recorded','payment_id',p_payment_id,'payment_status',p_status);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; ready boolean;
begin
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now();
 select exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=c.merchant_user_id) and exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null) and exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) into ready;
 select * into a from pitacco_private.mp_production_pix_attempt where store_id=p_store;
 return jsonb_build_object('attempt_id',a.id,'amount_cents',a.amount_cents,'merchant_user_id',coalesce(a.merchant_user_id,c.merchant_user_id),'ready',ready,'dispatch_state',a.dispatch_state,'payment_id',a.payment_id,'payment_status',a.payment_status,'observed_at',a.observed_at);
end $f$;
revoke all on function public.pitacco_mp_pilot_pix_authorize(uuid,text,integer,boolean,text),public.pitacco_mp_pilot_pix_claim(uuid,uuid,uuid,uuid,text),public.pitacco_mp_pilot_pix_record(uuid,uuid,uuid,uuid,text,text,integer,text),public.pitacco_mp_pilot_pix_status(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_pilot_pix_authorize(uuid,text,integer,boolean,text),public.pitacco_mp_pilot_pix_status(uuid) to authenticated;
grant execute on function public.pitacco_mp_pilot_pix_claim(uuid,uuid,uuid,uuid,text),public.pitacco_mp_pilot_pix_record(uuid,uuid,uuid,uuid,text,text,integer,text) to service_role;
create or replace function public.pitacco_mp_pilot_pix_read_scope(p_store uuid,p_actor uuid,p_session uuid,p_attempt uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; v pitacco_private.integration_credential_vault%rowtype;
begin
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and actor=p_actor and dispatch_state in ('claimed','unknown','recorded');
 if not found then raise exception 'Tentativa indisponível' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now() and merchant_user_id=a.merchant_user_id and platform_revision=a.platform_revision and credential_revision=a.credential_revision;
 if not found or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and expected_merchant_user_id=a.merchant_user_id) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=a.platform_revision and revoked_at is null) then raise exception 'Vínculo indisponível' using errcode='42501';end if;
 select * into v from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=a.credential_revision and revoked_at is null;
 if not found then raise exception 'Credencial indisponível' using errcode='42501';end if;
 return jsonb_build_object('attempt',jsonb_build_object('id',a.id,'store_id',p_store,'merchant_user_id',a.merchant_user_id,'amount_cents',100,'authorized',true,'dispatch_state',a.dispatch_state,'payment_id',a.payment_id),'credential',jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext),'expires_at',c.expires_at);
end $f$;
revoke all on function public.pitacco_mp_pilot_pix_read_scope(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_pilot_pix_read_scope(uuid,uuid,uuid,uuid) to service_role;
commit;
),
 authorized_at timestamptz not null default now(),
 claimed_at timestamptz,
 dispatch_state text not null default 'authorized' check(dispatch_state in ('authorized','claimed','unknown','recorded')),
 payment_id text unique check(payment_id ~ '^[1-9][0-9]{0,29}$'),
 payment_status text check(payment_status in ('pending','in_process','approved','rejected','cancelled','refunded','charged_back')),
 observed_at timestamptz,
 check((dispatch_state='recorded')=(payment_id is not null)),
 check((payment_id is null)=(payment_status is null)),
 check((dispatch_state='authorized')=(claimed_at is null))
);
alter table pitacco_private.mp_production_pix_attempt enable row level security;
revoke all on pitacco_private.mp_production_pix_attempt from public,anon,authenticated,service_role;
-- Explicitly opt in at the database after authorization flow and signed webhook are verified.
alter table pitacco_private.mp_production_pilot add column if not exists pix_enabled boolean not null default false;
create or replace function public.pitacco_mp_pilot_pix_authorize(p_store uuid,p_merchant_user_id text,p_amount_cents integer,p_confirm boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_connection%rowtype; a pitacco_private.mp_production_pix_attempt%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 if p_confirm is distinct from true or p_amount_cents is distinct from 100 then raise exception 'Confirmação explícita de R$ 1,00 necessária' using errcode='22023';end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now();
 if not found or c.merchant_user_id is distinct from p_merchant_user_id or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=c.merchant_user_id) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Piloto indisponível' using errcode='42501';end if;
 insert into pitacco_private.mp_production_pix_attempt(store_id,actor,session_id,merchant_user_id,platform_revision,credential_revision,amount_cents)
 values(p_store,auth.uid(),(auth.jwt()->>'session_id')::uuid,c.merchant_user_id,c.platform_revision,c.credential_revision,100) returning * into a;
 return jsonb_build_object('attempt_id',a.id,'amount_cents',100,'merchant_user_id',a.merchant_user_id,'dispatch_state',a.dispatch_state);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_claim(p_store uuid,p_actor uuid,p_session uuid,p_attempt uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; v pitacco_private.integration_credential_vault%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and actor=p_actor and session_id=p_session and dispatch_state='authorized' and authorized_at>now()-interval '5 minutes' for update;
 if not found then raise exception 'Tentativa indisponível' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now() and merchant_user_id=a.merchant_user_id and platform_revision=a.platform_revision and credential_revision=a.credential_revision;
 if not found or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=a.merchant_user_id) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=a.platform_revision and revoked_at is null) then raise exception 'Vínculo indisponível' using errcode='42501';end if;
 select * into v from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=a.credential_revision and revoked_at is null;
 if not found then raise exception 'Credencial indisponível' using errcode='42501';end if;
 update pitacco_private.mp_production_pix_attempt set dispatch_state='claimed',claimed_at=now() where id=a.id;
 return jsonb_build_object('attempt',jsonb_build_object('id',a.id,'store_id',p_store,'merchant_user_id',a.merchant_user_id,'amount_cents',100,'authorized',true,'dispatch_state','claimed'),'credential',jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext),'expires_at',c.expires_at);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_record(p_store uuid,p_actor uuid,p_session uuid,p_attempt uuid,p_payment_id text,p_status text,p_amount_cents integer,p_merchant_user_id text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and actor=p_actor and session_id=p_session and dispatch_state in ('claimed','unknown','recorded') for update;
 if not found or a.amount_cents is distinct from p_amount_cents or a.merchant_user_id is distinct from p_merchant_user_id then raise exception 'Tentativa divergente' using errcode='42501';end if;
 if p_payment_id is null and p_status is null and a.payment_id is null then
  update pitacco_private.mp_production_pix_attempt set dispatch_state='unknown' where id=a.id;
  return jsonb_build_object('dispatch_state','unknown');
 end if;
 if p_payment_id is null or p_payment_id !~ '^[1-9][0-9]{0,29}$' or p_status is null or p_status not in ('pending','in_process','approved','rejected','cancelled','refunded','charged_back') or (a.payment_id is not null and a.payment_id is distinct from p_payment_id) then raise exception 'Pagamento divergente' using errcode='22023';end if;
 if a.payment_status in ('approved','rejected','cancelled','refunded','charged_back') and p_status is distinct from a.payment_status and not (a.payment_status='approved' and p_status in ('refunded','charged_back')) then raise exception 'Transição não autorizada' using errcode='22023';end if;
 update pitacco_private.mp_production_pix_attempt set dispatch_state='recorded',payment_id=p_payment_id,payment_status=p_status,observed_at=now() where id=a.id;
 return jsonb_build_object('dispatch_state','recorded','payment_id',p_payment_id,'payment_status',p_status);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype;
begin
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 select * into a from pitacco_private.mp_production_pix_attempt where store_id=p_store;
 return jsonb_build_object('attempt_id',a.id,'amount_cents',a.amount_cents,'merchant_user_id',a.merchant_user_id,'dispatch_state',a.dispatch_state,'payment_id',a.payment_id,'payment_status',a.payment_status,'observed_at',a.observed_at);
end $f$;
revoke all on function public.pitacco_mp_pilot_pix_authorize(uuid,text,integer,boolean,text),public.pitacco_mp_pilot_pix_claim(uuid,uuid,uuid,uuid,text),public.pitacco_mp_pilot_pix_record(uuid,uuid,uuid,uuid,text,text,integer,text),public.pitacco_mp_pilot_pix_status(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_pilot_pix_authorize(uuid,text,integer,boolean,text),public.pitacco_mp_pilot_pix_status(uuid) to authenticated;
grant execute on function public.pitacco_mp_pilot_pix_claim(uuid,uuid,uuid,uuid,text),public.pitacco_mp_pilot_pix_record(uuid,uuid,uuid,uuid,text,text,integer,text) to service_role;
commit;
 then raise exception 'Confirmação explícita de R$ 1,00 necessária' using errcode='22023';end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now();
 if not found or c.merchant_user_id is distinct from p_merchant_user_id or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=c.merchant_user_id) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Piloto indisponível' using errcode='42501';end if;
 insert into pitacco_private.mp_production_pix_attempt(store_id,actor,session_id,merchant_user_id,platform_revision,credential_revision,amount_cents)
 values(p_store,auth.uid(),(auth.jwt()->>'session_id')::uuid,c.merchant_user_id,c.platform_revision,c.credential_revision,100) returning * into a;
 return jsonb_build_object('attempt_id',a.id,'amount_cents',100,'merchant_user_id',a.merchant_user_id,'dispatch_state',a.dispatch_state);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_claim(p_store uuid,p_actor uuid,p_session uuid,p_attempt uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; v pitacco_private.integration_credential_vault%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and actor=p_actor and session_id=p_session and dispatch_state='authorized' and authorized_at>now()-interval '5 minutes' for update;
 if not found then raise exception 'Tentativa indisponível' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now() and merchant_user_id=a.merchant_user_id and platform_revision=a.platform_revision and credential_revision=a.credential_revision;
 if not found or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=a.merchant_user_id) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=a.platform_revision and revoked_at is null) then raise exception 'Vínculo indisponível' using errcode='42501';end if;
 select * into v from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=a.credential_revision and revoked_at is null;
 if not found then raise exception 'Credencial indisponível' using errcode='42501';end if;
 update pitacco_private.mp_production_pix_attempt set dispatch_state='claimed',claimed_at=now() where id=a.id;
 return jsonb_build_object('attempt',jsonb_build_object('id',a.id,'store_id',p_store,'merchant_user_id',a.merchant_user_id,'amount_cents',100,'authorized',true,'dispatch_state','claimed'),'credential',jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext),'expires_at',c.expires_at);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_record(p_store uuid,p_actor uuid,p_session uuid,p_attempt uuid,p_payment_id text,p_status text,p_amount_cents integer,p_merchant_user_id text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and actor=p_actor and session_id=p_session and dispatch_state in ('claimed','unknown','recorded') for update;
 if not found or a.amount_cents is distinct from p_amount_cents or a.merchant_user_id is distinct from p_merchant_user_id then raise exception 'Tentativa divergente' using errcode='42501';end if;
 if p_payment_id is null and p_status is null and a.payment_id is null then
  update pitacco_private.mp_production_pix_attempt set dispatch_state='unknown' where id=a.id;
  return jsonb_build_object('dispatch_state','unknown');
 end if;
 if p_payment_id is null or p_payment_id !~ '^[1-9][0-9]{0,29}$' or p_status is null or p_status not in ('pending','in_process','approved','rejected','cancelled','refunded','charged_back') or (a.payment_id is not null and a.payment_id is distinct from p_payment_id) then raise exception 'Pagamento divergente' using errcode='22023';end if;
 if a.payment_status in ('approved','rejected','cancelled','refunded','charged_back') and p_status is distinct from a.payment_status and not (a.payment_status='approved' and p_status in ('refunded','charged_back')) then raise exception 'Transição não autorizada' using errcode='22023';end if;
 update pitacco_private.mp_production_pix_attempt set dispatch_state='recorded',payment_id=p_payment_id,payment_status=p_status,observed_at=now() where id=a.id;
 return jsonb_build_object('dispatch_state','recorded','payment_id',p_payment_id,'payment_status',p_status);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype;
begin
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 select * into a from pitacco_private.mp_production_pix_attempt where store_id=p_store;
 return jsonb_build_object('attempt_id',a.id,'amount_cents',a.amount_cents,'merchant_user_id',a.merchant_user_id,'dispatch_state',a.dispatch_state,'payment_id',a.payment_id,'payment_status',a.payment_status,'observed_at',a.observed_at);
end $f$;
revoke all on function public.pitacco_mp_pilot_pix_authorize(uuid,text,integer,boolean,text),public.pitacco_mp_pilot_pix_claim(uuid,uuid,uuid,uuid,text),public.pitacco_mp_pilot_pix_record(uuid,uuid,uuid,uuid,text,text,integer,text),public.pitacco_mp_pilot_pix_status(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_pilot_pix_authorize(uuid,text,integer,boolean,text),public.pitacco_mp_pilot_pix_status(uuid) to authenticated;
grant execute on function public.pitacco_mp_pilot_pix_claim(uuid,uuid,uuid,uuid,text),public.pitacco_mp_pilot_pix_record(uuid,uuid,uuid,uuid,text,text,integer,text) to service_role;
commit;
),
 authorized_at timestamptz not null default now(),
 claimed_at timestamptz,
 dispatch_state text not null default 'authorized' check(dispatch_state in ('authorized','claimed','unknown','recorded')),
 payment_id text unique check(payment_id ~ '^[1-9][0-9]{0,29}$'),
 payment_status text check(payment_status in ('pending','in_process','approved','rejected','cancelled','refunded','charged_back')),
 observed_at timestamptz,
 check((dispatch_state='recorded')=(payment_id is not null)),
 check((payment_id is null)=(payment_status is null)),
 check((dispatch_state='authorized')=(claimed_at is null))
);
alter table pitacco_private.mp_production_pix_attempt enable row level security;
revoke all on pitacco_private.mp_production_pix_attempt from public,anon,authenticated,service_role;
-- Explicitly opt in at the database after authorization flow and signed webhook are verified.
alter table pitacco_private.mp_production_pilot add column if not exists pix_enabled boolean not null default false;
create or replace function public.pitacco_mp_pilot_pix_authorize(p_store uuid,p_merchant_user_id text,p_amount_cents integer,p_confirm boolean)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare c pitacco_private.mp_production_oauth_connection%rowtype; a pitacco_private.mp_production_pix_attempt%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 if p_confirm is distinct from true or p_amount_cents is distinct from 100 then raise exception 'Confirmação explícita de R$ 1,00 necessária' using errcode='22023';end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now();
 if not found or c.merchant_user_id is distinct from p_merchant_user_id or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=c.merchant_user_id) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Piloto indisponível' using errcode='42501';end if;
 insert into pitacco_private.mp_production_pix_attempt(store_id,actor,session_id,merchant_user_id,platform_revision,credential_revision,amount_cents)
 values(p_store,auth.uid(),(auth.jwt()->>'session_id')::uuid,c.merchant_user_id,c.platform_revision,c.credential_revision,100) returning * into a;
 return jsonb_build_object('attempt_id',a.id,'amount_cents',100,'merchant_user_id',a.merchant_user_id,'dispatch_state',a.dispatch_state);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_claim(p_store uuid,p_actor uuid,p_session uuid,p_attempt uuid)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; v pitacco_private.integration_credential_vault%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and actor=p_actor and session_id=p_session and dispatch_state='authorized' and authorized_at>now()-interval '5 minutes' for update;
 if not found then raise exception 'Tentativa indisponível' using errcode='42501';end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now() and merchant_user_id=a.merchant_user_id and platform_revision=a.platform_revision and credential_revision=a.credential_revision;
 if not found or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=a.merchant_user_id) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=a.platform_revision and revoked_at is null) then raise exception 'Vínculo indisponível' using errcode='42501';end if;
 select * into v from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=a.credential_revision and revoked_at is null;
 if not found then raise exception 'Credencial indisponível' using errcode='42501';end if;
 update pitacco_private.mp_production_pix_attempt set dispatch_state='claimed',claimed_at=now() where id=a.id;
 return jsonb_build_object('attempt',jsonb_build_object('id',a.id,'store_id',p_store,'merchant_user_id',a.merchant_user_id,'amount_cents',100,'authorized',true,'dispatch_state','claimed'),'credential',jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext),'expires_at',c.expires_at);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_record(p_store uuid,p_actor uuid,p_session uuid,p_attempt uuid,p_payment_id text,p_status text,p_amount_cents integer,p_merchant_user_id text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and actor=p_actor and session_id=p_session and dispatch_state in ('claimed','unknown','recorded') for update;
 if not found or a.amount_cents is distinct from p_amount_cents or a.merchant_user_id is distinct from p_merchant_user_id then raise exception 'Tentativa divergente' using errcode='42501';end if;
 if p_payment_id is null and p_status is null and a.payment_id is null then
  update pitacco_private.mp_production_pix_attempt set dispatch_state='unknown' where id=a.id;
  return jsonb_build_object('dispatch_state','unknown');
 end if;
 if p_payment_id is null or p_payment_id !~ '^[1-9][0-9]{0,29}$' or p_status is null or p_status not in ('pending','in_process','approved','rejected','cancelled','refunded','charged_back') or (a.payment_id is not null and a.payment_id is distinct from p_payment_id) then raise exception 'Pagamento divergente' using errcode='22023';end if;
 if a.payment_status in ('approved','rejected','cancelled','refunded','charged_back') and p_status is distinct from a.payment_status and not (a.payment_status='approved' and p_status in ('refunded','charged_back')) then raise exception 'Transição não autorizada' using errcode='22023';end if;
 update pitacco_private.mp_production_pix_attempt set dispatch_state='recorded',payment_id=p_payment_id,payment_status=p_status,observed_at=now() where id=a.id;
 return jsonb_build_object('dispatch_state','recorded','payment_id',p_payment_id,'payment_status',p_status);
end $f$;
create or replace function public.pitacco_mp_pilot_pix_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype;
begin
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 select * into a from pitacco_private.mp_production_pix_attempt where store_id=p_store;
 return jsonb_build_object('attempt_id',a.id,'amount_cents',a.amount_cents,'merchant_user_id',a.merchant_user_id,'dispatch_state',a.dispatch_state,'payment_id',a.payment_id,'payment_status',a.payment_status,'observed_at',a.observed_at);
end $f$;
revoke all on function public.pitacco_mp_pilot_pix_authorize(uuid,text,integer,boolean,text),public.pitacco_mp_pilot_pix_claim(uuid,uuid,uuid,uuid,text),public.pitacco_mp_pilot_pix_record(uuid,uuid,uuid,uuid,text,text,integer,text),public.pitacco_mp_pilot_pix_status(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_pilot_pix_authorize(uuid,text,integer,boolean,text),public.pitacco_mp_pilot_pix_status(uuid) to authenticated;
grant execute on function public.pitacco_mp_pilot_pix_claim(uuid,uuid,uuid,uuid,text),public.pitacco_mp_pilot_pix_record(uuid,uuid,uuid,uuid,text,text,integer,text) to service_role;
commit;
