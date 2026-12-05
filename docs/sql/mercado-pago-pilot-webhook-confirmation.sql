-- Signed receipt reconciliation, pilot only. Does not enable checkout or change orders.
begin;
alter table pitacco_private.mp_production_pix_attempt
 add column if not exists webhook_verified_at timestamptz,
 add column if not exists webhook_verified_status text,
 add column if not exists webhook_receipt_id uuid,
 add column if not exists webhook_received_at timestamptz,
 add column if not exists provider_updated_at timestamptz;
create index if not exists mp_production_inbox_payment_received_idx on pitacco_private.mercado_pago_production_webhook_inbox(payment_id,received_at desc);
create or replace function public.pitacco_mp_pilot_webhook_scope(p_payment_id text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; v pitacco_private.integration_credential_vault%rowtype; r pitacco_private.mercado_pago_production_webhook_inbox%rowtype;
begin
 select * into a from pitacco_private.mp_production_pix_attempt where payment_id=p_payment_id and dispatch_state='recorded';
 if not found then return null;end if;
 select * into r from pitacco_private.mercado_pago_production_webhook_inbox where payment_id=a.payment_id and revision=a.platform_revision order by received_at desc,id desc limit 1;
 if not found or (a.webhook_received_at is not null and (r.received_at,r.id)<=(a.webhook_received_at,a.webhook_receipt_id)) then return null;end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=a.store_id and merchant_user_id=a.merchant_user_id and platform_revision=a.platform_revision and credential_revision=a.credential_revision and expires_at>now();
 if not found or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=a.store_id and enabled and expected_merchant_user_id=a.merchant_user_id) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=a.platform_revision and revoked_at is null) then raise exception 'Vínculo indisponível' using errcode='42501';end if;
 select * into v from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=a.store_id and revision=a.credential_revision and revoked_at is null;
 if not found then raise exception 'Credencial indisponível' using errcode='42501';end if;
 return jsonb_build_object('receipt_id',r.id,'attempt',jsonb_build_object('id',a.id,'store_id',a.store_id,'merchant_user_id',a.merchant_user_id,'amount_cents',a.amount_cents,'authorized',true,'dispatch_state','recorded','payment_id',a.payment_id),'credential',jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext),'expires_at',c.expires_at);
end $f$;
create or replace function public.pitacco_mp_pilot_webhook_apply(p_receipt uuid,p_attempt uuid,p_payment_id text,p_store uuid,p_merchant_user_id text,p_amount_cents integer,p_status text,p_provider_updated_at timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype; r pitacco_private.mercado_pago_production_webhook_inbox%rowtype;
begin
 perform pg_advisory_xact_lock(51888595,1);
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and merchant_user_id=p_merchant_user_id and payment_id=p_payment_id and amount_cents=p_amount_cents and dispatch_state='recorded' for update;
 if not found then raise exception 'Pagamento divergente' using errcode='42501';end if;
 select * into r from pitacco_private.mercado_pago_production_webhook_inbox where id=p_receipt and payment_id=a.payment_id and revision=a.platform_revision;
 if not found then raise exception 'Notificação divergente' using errcode='42501';end if;
 if not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=a.store_id and enabled and expected_merchant_user_id=a.merchant_user_id) or not exists(select 1 from pitacco_private.mp_production_oauth_connection where store_id=a.store_id and merchant_user_id=a.merchant_user_id and platform_revision=a.platform_revision and credential_revision=a.credential_revision and expires_at>now()) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=a.store_id and revision=a.credential_revision and revoked_at is null) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=a.platform_revision and revoked_at is null) then raise exception 'Vínculo indisponível' using errcode='42501';end if;
 if p_status is null or p_status not in ('pending','in_process','approved','rejected','cancelled','refunded','charged_back') or p_provider_updated_at is null or not isfinite(p_provider_updated_at) or p_provider_updated_at>now()+interval '5 minutes' then raise exception 'Estado inválido' using errcode='22023';end if;
 if a.webhook_received_at is not null and (r.received_at,r.id)<=(a.webhook_received_at,a.webhook_receipt_id) then return jsonb_build_object('processed',true,'duplicate',true,'payment_status',a.payment_status);end if;
 if (a.provider_updated_at is not null and p_provider_updated_at<a.provider_updated_at) or (a.provider_updated_at=p_provider_updated_at and a.payment_status is distinct from p_status) or (a.payment_status in ('approved','rejected','cancelled','refunded','charged_back') and p_status is distinct from a.payment_status and not (a.payment_status='approved' and p_status in ('refunded','charged_back'))) then
  update pitacco_private.mp_production_pix_attempt set webhook_receipt_id=r.id,webhook_received_at=r.received_at where id=a.id;
  return jsonb_build_object('processed',true,'stale',true,'payment_status',a.payment_status);
 end if;
 update pitacco_private.mp_production_pix_attempt set payment_status=p_status,observed_at=now(),provider_updated_at=p_provider_updated_at,webhook_verified_at=now(),webhook_verified_status=p_status,webhook_receipt_id=r.id,webhook_received_at=r.received_at where id=a.id;
 return jsonb_build_object('processed',true,'payment_status',p_status);
end $f$;
revoke all on function public.pitacco_mp_pilot_webhook_scope(text),public.pitacco_mp_pilot_webhook_apply(uuid,uuid,text,uuid,text,integer,text,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_pilot_webhook_scope(text),public.pitacco_mp_pilot_webhook_apply(uuid,uuid,text,uuid,text,integer,text,timestamptz) to service_role;
create or replace function public.pitacco_mp_pilot_pix_status(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; ready boolean;
begin
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=p_store and expires_at>now();
 select exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=c.merchant_user_id) and exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=p_store and revision=c.credential_revision and revoked_at is null) and exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) into ready;
 select * into a from pitacco_private.mp_production_pix_attempt where store_id=p_store;
 return jsonb_build_object('attempt_id',a.id,'amount_cents',a.amount_cents,'merchant_user_id',coalesce(a.merchant_user_id,c.merchant_user_id),'ready',ready,'dispatch_state',a.dispatch_state,'payment_id',a.payment_id,'payment_status',a.payment_status,'observed_at',a.observed_at,'webhook_verified_at',a.webhook_verified_at,'webhook_verified_status',a.webhook_verified_status);
end $f$;

commit;
