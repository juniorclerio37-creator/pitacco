-- One explicit resend of the identical original payment request, never a new attempt.
-- Existing unknown results remain protected; no new payment or provider release is enabled.
begin;
alter table pitacco_private.mp_production_pix_attempt add column if not exists retry_claimed_at timestamptz;
create or replace function public.pitacco_mp_pilot_pix_retry_claim(p_store uuid,p_actor uuid,p_session uuid,p_attempt uuid,p_payer_binding text)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare a pitacco_private.mp_production_pix_attempt%rowtype; scope jsonb;
begin
 perform pg_advisory_xact_lock(51888595,1);
 if not coalesce(pitacco_private.mp_production_pilot_allowed(p_store,p_actor,p_session::text),false) then raise exception 'Sem permissão' using errcode='42501';end if;
 select * into a from pitacco_private.mp_production_pix_attempt where id=p_attempt and store_id=p_store and actor=p_actor and session_id=p_session and payer_binding=p_payer_binding and dispatch_state='unknown' and payment_id is null and retry_claimed_at is null and claimed_at>now()-interval '1 hour' and claimed_at<now()-interval '30 seconds' for update;
 if not found or not exists(select 1 from pitacco_private.mp_production_pilot where singleton and store_id=p_store and enabled and pix_enabled and expected_merchant_user_id=a.merchant_user_id) then raise exception 'Reenvio indisponível' using errcode='42501';end if;
 scope:=public.pitacco_mp_pilot_pix_read_scope(p_store,p_actor,p_session,p_attempt);
 if scope->'attempt'->>'id' is distinct from p_attempt::text or scope->'attempt'->>'merchant_user_id' is distinct from a.merchant_user_id then raise exception 'Tentativa divergente' using errcode='42501';end if;
 update pitacco_private.mp_production_pix_attempt set retry_claimed_at=now(),dispatch_state='claimed' where id=a.id;
 return jsonb_set(scope,'{attempt,dispatch_state}','"claimed"'::jsonb);
end $f$;
revoke all on function public.pitacco_mp_pilot_pix_retry_claim(uuid,uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_pilot_pix_retry_claim(uuid,uuid,uuid,uuid,text) to service_role;
create or replace function public.pitacco_mp_pilot_pix_retry_status(p_store uuid)
returns boolean language plpgsql stable security definer set search_path='' as $f$
begin
 perform public.pitacco_mp_production_oauth_authorize(p_store);
 return exists(select 1 from pitacco_private.mp_production_pix_attempt a join pitacco_private.mp_production_pilot p on p.store_id=a.store_id and p.enabled and p.pix_enabled and p.expected_merchant_user_id=a.merchant_user_id where a.store_id=p_store and a.actor=auth.uid() and a.session_id::text=auth.jwt()->>'session_id' and a.dispatch_state='unknown' and a.payment_id is null and a.retry_claimed_at is null and a.claimed_at>now()-interval '1 hour' and a.claimed_at<now()-interval '30 seconds');
end $f$;
revoke all on function public.pitacco_mp_pilot_pix_retry_status(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_pilot_pix_retry_status(uuid) to authenticated;
commit;
