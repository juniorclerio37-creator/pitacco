-- Production signature receipts only. No order, payment status or commercial release changes. No settlement or release.
begin;
create table if not exists pitacco_private.mercado_pago_production_webhook_inbox(
 id uuid primary key default gen_random_uuid(),
 revision bigint not null check(revision>0),
 payment_id text not null check(payment_id ~ '^[0-9]{1,30}$'),
 request_id text not null check(request_id ~ '^[A-Za-z0-9._-]{1,128}$'),
 signed_timestamp text not null check(signed_timestamp ~ '^[0-9]{10,13}$'),
 received_at timestamptz not null default now(),
 unique(request_id,signed_timestamp)
);
alter table pitacco_private.mercado_pago_production_webhook_inbox enable row level security;
revoke all on pitacco_private.mercado_pago_production_webhook_inbox from public,anon,authenticated,service_role;
create or replace function public.pitacco_mp_webhook_production_envelope()
returns jsonb language sql stable security definer set search_path='' as $f$
 select jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext)
 from pitacco_private.integration_credential_vault v where v.provider='mercado-pago' and v.environment='production' and v.store_id is null and v.revoked_at is null order by v.revision desc limit 1
$f$;
create or replace function public.pitacco_mp_webhook_production_record(p_revision bigint,p_payment_id text,p_request_id text,p_timestamp text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare saved pitacco_private.mercado_pago_production_webhook_inbox%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revoked_at is null and revision=p_revision) then raise exception 'Credencial indisponível' using errcode='42501';end if;
 insert into pitacco_private.mercado_pago_production_webhook_inbox(revision,payment_id,request_id,signed_timestamp)
 values(p_revision,p_payment_id,p_request_id,p_timestamp) on conflict(request_id,signed_timestamp) do nothing returning * into saved;
 if found then return jsonb_build_object('recorded',true,'duplicate',false);end if;
 select * into saved from pitacco_private.mercado_pago_production_webhook_inbox where request_id=p_request_id and signed_timestamp=p_timestamp;
 if not found or saved.payment_id is distinct from p_payment_id then raise exception 'Notificação divergente' using errcode='23505';end if;
 return jsonb_build_object('recorded',true,'duplicate',true);
end $f$;
create or replace function public.pitacco_mp_webhook_production_diagnostics()
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or auth.jwt()->>'aal' is distinct from 'aal2' or not pitacco_private.integration_vault_owner_allowed(auth.uid(),auth.jwt()->>'session_id') then raise exception 'Sem permissão' using errcode='42501';end if;
 return jsonb_build_object('received_24h',(select count(*) from pitacco_private.mercado_pago_production_webhook_inbox where received_at>=now()-interval '24 hours'),'recent',coalesce((select jsonb_agg(jsonb_build_object('received_at',received_at,'state','signature_verified') order by received_at desc) from (select received_at from pitacco_private.mercado_pago_production_webhook_inbox order by received_at desc limit 20) s),'[]'::jsonb),'payment_confirmation',false);
end $f$;
revoke all on function public.pitacco_mp_webhook_production_envelope(),public.pitacco_mp_webhook_production_record(bigint,text,text,text),public.pitacco_mp_webhook_production_diagnostics() from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_webhook_production_envelope(),public.pitacco_mp_webhook_production_record(bigint,text,text,text) to service_role;
grant execute on function public.pitacco_mp_webhook_production_diagnostics() to authenticated;
commit;
