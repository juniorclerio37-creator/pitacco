-- Read-only reconciliation for cancelled orders paid by Mercado Pago.
-- Cancellation alone is not a refund. No provider requests or money movement.
begin;
create or replace function public.pitacco_mp_cancelled_payment_review(p_store uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $f$
begin
 if auth.uid() is null or not coalesce(pitacco_private.integration_lalamove_manager_allowed(p_store,auth.uid(),auth.jwt()->>'session_id'),false) then
  raise exception 'Sem permissão' using errcode='42501';
 end if;
 return coalesce((select jsonb_agg(to_jsonb(q) order by q.priority,q.provider_updated_at desc,q.intent_id) from (
  select i.id as intent_id, o.id as order_id, i.payment_id,i.amount_cents,i.payment_status,i.provider_updated_at,
   case when i.payment_status='approved' then 0 else 1 end as priority
  from pitacco_private.mp_commercial_pix_intent i
  join public.orders o on o.id=i.order_id and o.store_id=i.store_id and o.request_id=i.checkout_id
  where i.store_id=p_store and o.source='proprio' and o.status='cancelled'
    and i.finalization_state='completed' and i.dispatch_state='recorded'
    and i.payment_status in ('approved','refunded','charged_back')
    and i.approved_at is not null and i.payment_id is not null
    and o.receipt->>'mp_payment_id'=i.payment_id
  order by priority,i.provider_updated_at desc,i.id limit 100
 ) q),'[]'::jsonb);
end $f$;
revoke all on function public.pitacco_mp_cancelled_payment_review(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_mp_cancelled_payment_review(uuid) to authenticated;
-- Public tracking discloses only a coarse state for the same unexpired token.
create or replace function public.pitacco_track_cancelled_pix(p_token uuid)
returns text language sql stable security definer set search_path='' as $f$
 select case i.payment_status when 'approved' then 'review_required'
  when 'refunded' then 'refunded' when 'charged_back' then 'review_required' end
 from public.public_checkouts c
 join public.orders o on o.id=c.order_id and o.store_id=c.store_id
 join pitacco_private.mp_commercial_pix_intent i on i.order_id=o.id and i.store_id=o.store_id and i.checkout_id=o.request_id
 where c.tracking_token=p_token and c.expires_at>now()
 and o.source='proprio' and o.status='cancelled'
 and i.finalization_state='completed' and i.dispatch_state='recorded'
 and i.approved_at is not null and i.payment_id is not null
 and i.payment_status in ('approved','refunded','charged_back')
 and o.receipt->>'mp_payment_id'=i.payment_id
 limit 1
$f$;
revoke all on function public.pitacco_track_cancelled_pix(uuid) from public,anon,authenticated,service_role;
grant execute on function public.pitacco_track_cancelled_pix(uuid) to anon,authenticated;
notify pgrst,'reload schema';
commit;
