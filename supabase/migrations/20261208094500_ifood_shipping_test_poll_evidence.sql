-- Read-only diagnostics for the existing Shipping test worker; no extra polling.
create or replace function public.pitacco_ifood_shipping_test_poll_evidence(p_merchant uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m pitacco_private.ifood_merchants%rowtype;
begin
 select * into m from pitacco_private.ifood_merchants
 where merchant_id=p_merchant and test_only and enabled and credential is null;
 if not found then raise exception 'test merchant not authorized' using errcode='42501'; end if;
 return jsonb_build_object(
 'checked_at',now(),'last_poll_ok',m.last_poll_ok,'poll_after',m.poll_after,
 'lease_active',m.poll_lease is not null and m.poll_after>now(),
 'polls',coalesce((select jsonb_agg(to_jsonb(x) order by x.checked_at desc,x.id desc) from
 (select id,checked_at,http,events,acknowledged,ok from pitacco_private.ifood_shipping_test_poll_log
 where merchant_id=p_merchant and checked_at>=now()-interval '1 day'
 order by checked_at desc,id desc limit 30)x),'[]'::jsonb),
 'events',coalesce((select jsonb_agg(to_jsonb(x) order by x.received_at desc,x.id desc) from
 (select id,code,event_at,received_at from pitacco_private.ifood_shipping_test_events
 where merchant_id=p_merchant and received_at>=now()-interval '1 day'
 order by received_at desc,id desc limit 30)x),'[]'::jsonb));
end $$;
revoke all on function public.pitacco_ifood_shipping_test_poll_evidence(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_ifood_shipping_test_poll_evidence(uuid) to service_role;
