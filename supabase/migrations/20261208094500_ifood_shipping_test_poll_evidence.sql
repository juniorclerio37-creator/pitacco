-- Preserve the existing lease, cadence and finish function. Older workers can
-- still finish polls; newer workers attach observed request metadata atomically.
alter table pitacco_private.ifood_shipping_test_poll_log
 add column if not exists client_id uuid,
 add column if not exists request_started_at timestamptz,
 add column if not exists event_attempts jsonb;

create or replace function public.pitacco_ifood_shipping_test_finish_evidence(
 p_merchant uuid,p_lease uuid,p_http integer,p_events integer,p_acked integer,p_ok boolean,
 p_client uuid,p_started timestamptz,p_attempts jsonb)
returns boolean language plpgsql security definer set search_path='' as $$
begin
 if p_client is null or jsonb_typeof(p_attempts) is distinct from 'array' or jsonb_array_length(p_attempts)>100 then
  raise exception 'invalid poll evidence';
 end if;
 if not public.pitacco_ifood_shipping_test_finish_poll(p_merchant,p_lease,p_http,p_events,p_acked,p_ok) then return false; end if;
 -- The original finish function holds the merchant row lock until commit.
 update pitacco_private.ifood_shipping_test_poll_log set
 client_id=p_client,request_started_at=p_started,event_attempts=p_attempts
 where id=(select id from pitacco_private.ifood_shipping_test_poll_log
 where merchant_id=p_merchant order by id desc limit 1);
 return true;
end $$;
revoke all on function public.pitacco_ifood_shipping_test_finish_evidence(uuid,uuid,integer,integer,integer,boolean,uuid,timestamptz,jsonb) from public,anon,authenticated;
grant execute on function public.pitacco_ifood_shipping_test_finish_evidence(uuid,uuid,integer,integer,integer,boolean,uuid,timestamptz,jsonb) to service_role;

-- Expose only schedule metadata, never cron command text or queue secrets.
create or replace function pitacco_private.ifood_shipping_scheduler_summary()
returns jsonb language plpgsql stable security invoker set search_path='' as $scheduler$
declare result jsonb;
begin
 if to_regclass('cron.job') is null then
  return jsonb_build_object('available',false,'reason','cron_unavailable');
 end if;
 execute $q$
 select jsonb_build_object('available',true,'jobs',coalesce(jsonb_agg(jsonb_build_object(
 'active',active,'schedule',schedule,
 'target',case
 when command like '%http://api-gw:8000/functions/v1/ifood-orders/retry%' then 'pitacco_internal_gateway'
 when command like '%https://api.pitacco.com.br/functions/v1/ifood-orders/retry%' then 'pitacco_api'
 when command like '%mdevzehqcpcgxspwbiyz.supabase.co%' then 'legacy_cloud'
 else 'other' end)),'[]'::jsonb))
 from cron.job where jobname='pitacco-ifood-orders'
 $q$ into result;
 return result;
exception when insufficient_privilege or undefined_table or undefined_column then
 return jsonb_build_object('available',false,'reason','cron_metadata_unavailable');
end $scheduler$;
revoke all on function pitacco_private.ifood_shipping_scheduler_summary() from public,anon,authenticated;

-- Read-only diagnostics for the existing Shipping test worker; no extra polling.
create or replace function public.pitacco_ifood_shipping_test_poll_evidence(p_merchant uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare m pitacco_private.ifood_merchants%rowtype;
begin
 select * into m from pitacco_private.ifood_merchants
 where merchant_id=p_merchant and test_only and enabled and credential is null;
 if not found then raise exception 'test merchant not authorized' using errcode='42501'; end if;
 return jsonb_build_object(
 'scheduler',pitacco_private.ifood_shipping_scheduler_summary(),
 'checked_at',now(),'last_poll_ok',m.last_poll_ok,'poll_after',m.poll_after,
 'lease_active',m.poll_lease is not null and m.poll_after>now(),
 'polls',coalesce((select jsonb_agg(to_jsonb(x) order by x.checked_at desc,x.id desc) from
 (select id,checked_at,http,events,acknowledged,ok,client_id,request_started_at,event_attempts from pitacco_private.ifood_shipping_test_poll_log
 where merchant_id=p_merchant and checked_at>=now()-interval '1 day'
 order by checked_at desc,id desc limit 30)x),'[]'::jsonb),
 'events',coalesce((select jsonb_agg(to_jsonb(x) order by x.received_at desc,x.id desc) from
 (select id,code,event_at,received_at from pitacco_private.ifood_shipping_test_events
 where merchant_id=p_merchant and received_at>=now()-interval '1 day'
 order by received_at desc,id desc limit 30)x),'[]'::jsonb));
end $$;
revoke all on function public.pitacco_ifood_shipping_test_poll_evidence(uuid) from public,anon,authenticated;
grant execute on function public.pitacco_ifood_shipping_test_poll_evidence(uuid) to service_role;
