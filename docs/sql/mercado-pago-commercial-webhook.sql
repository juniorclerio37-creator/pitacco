-- Reconcile only known commercial payment IDs with an already verified
-- production webhook receipt. No checkout creation from notification contents.
begin;
alter table pitacco_private.mp_commercial_pix_intent
 add column if not exists webhook_receipt_id uuid references pitacco_private.mercado_pago_production_webhook_inbox(id),
 add column if not exists webhook_received_at timestamptz;
create or replace function public.pitacco_mp_commercial_webhook_scope(p_payment_id text)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
declare a pitacco_private.mp_commercial_pix_intent%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; v pitacco_private.integration_credential_vault%rowtype; r pitacco_private.mercado_pago_production_webhook_inbox%rowtype;
begin
 select * into a from pitacco_private.mp_commercial_pix_intent where payment_id=p_payment_id and dispatch_state='recorded';
 if not found then return null;end if;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=a.store_id and merchant_user_id=a.merchant_user_id and expires_at>now();
 if not found then raise exception 'Conta indisponível' using errcode='42501';end if;
 -- The current authorized revision can read historical payments belonging
 -- to the same seller. The original intent revisions remain immutable.
 select * into r from pitacco_private.mercado_pago_production_webhook_inbox where payment_id=a.payment_id and revision=c.platform_revision order by received_at desc,id desc limit 1;
 if not found or (a.webhook_received_at is not null and (r.received_at,r.id)<=(a.webhook_received_at,a.webhook_receipt_id)) then return null;end if;
 select * into v from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=c.store_id and revision=c.credential_revision and revoked_at is null;
 if not found or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Credencial indisponível' using errcode='42501';end if;
 return jsonb_build_object('receipt_id',r.id,'attempt',jsonb_build_object('id',a.id,'checkout_id',a.checkout_id,'store_id',a.store_id,'merchant_user_id',a.merchant_user_id,'amount_cents',a.amount_cents,'currency','BRL','authorized',true,'dispatch_state',a.dispatch_state,'payment_id',a.payment_id),'credential',jsonb_build_object('version',1,'revision',v.revision,'key_id',v.key_id,'iv',v.iv,'ciphertext',v.ciphertext),'expires_at',c.expires_at);
end $f$;
create or replace function public.pitacco_mp_commercial_webhook_apply(p_receipt uuid,p_intent uuid,p_payment_id text,p_store uuid,p_merchant_user_id text,p_amount_cents integer,p_status text,p_provider_updated_at timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_commercial_pix_intent%rowtype; r pitacco_private.mercado_pago_production_webhook_inbox%rowtype; c pitacco_private.mp_production_oauth_connection%rowtype; status text; result jsonb;
begin
 select * into a from pitacco_private.mp_commercial_pix_intent where id=p_intent and payment_id=p_payment_id and store_id=p_store and merchant_user_id=p_merchant_user_id and amount_cents=p_amount_cents;
 if not found then raise exception 'Pagamento divergente' using errcode='42501';end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('mp-commercial-pix:'||a.store_id::text||':'||a.checkout_id::text,0));
 select * into a from pitacco_private.mp_commercial_pix_intent where id=p_intent for update;
 select * into c from pitacco_private.mp_production_oauth_connection where store_id=a.store_id and merchant_user_id=a.merchant_user_id and expires_at>now();
 if not found or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id=a.store_id and revision=c.credential_revision and revoked_at is null) or not exists(select 1 from pitacco_private.integration_credential_vault where provider='mercado-pago' and environment='production' and store_id is null and revision=c.platform_revision and revoked_at is null) then raise exception 'Conta indisponível' using errcode='42501';end if;
 select * into r from pitacco_private.mercado_pago_production_webhook_inbox where id=p_receipt and payment_id=a.payment_id and revision=c.platform_revision;
 if not found then raise exception 'Notificação divergente' using errcode='42501';end if;
 if a.webhook_received_at is not null and (r.received_at,r.id)<=(a.webhook_received_at,a.webhook_receipt_id) then return jsonb_build_object('processed',true,'duplicate',true,'payment_status',a.payment_status);end if;
 status:=pitacco_private.mp_commercial_pix_record(a.id,a.store_id,a.merchant_user_id,a.amount_cents,a.payment_id,p_status,p_provider_updated_at);
 update pitacco_private.mp_commercial_pix_intent set webhook_receipt_id=r.id,webhook_received_at=r.received_at where id=a.id;
 if status='approved' then result:=pitacco_private.mp_commercial_checkout_finalize(a.id);end if;
 return jsonb_build_object('processed',true,'payment_status',status,'finalization_state',result->>'state');
end $f$;
revoke all on function public.pitacco_mp_commercial_webhook_scope(text),public.pitacco_mp_commercial_webhook_apply(uuid,uuid,text,uuid,text,integer,text,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_commercial_webhook_scope(text),public.pitacco_mp_commercial_webhook_apply(uuid,uuid,text,uuid,text,integer,text,timestamptz) to service_role;
commit;
